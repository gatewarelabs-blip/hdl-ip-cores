// -----------------------------------------------------------------------------
// rs_decoder (BASIC) : Reed-Solomon decoder RS(NS, NS-2T) over GF(2^M), corrects up to
//              T symbol errors, 1 symbol/clock continuous throughput.
//              T and NS are compile-time parameters; the ADVANCED version takes
//              t and the block length as run-time inputs.
//  Architecture (all constants derived at elaboration, no external tables)
//   1. Syndrome unit    : 2T Horner cells, constant multipliers, runs while the
//                         block streams in.
//   2. iBM engine       : inversion-less Berlekamp-Massey, one iteration per
//                         clock, 3(T+1) general GF multipliers; the error
//                         evaluator Omega is produced by the same inner-product
//                         array (T more clocks). Total 3T+3 clocks per block.
//   3. Chien + Forney   : evaluated while the block is read back from a
//                         3-block ring buffer; one position per clock, one
//                         inversion ROM, 5-stage pipelined correction.
//  Because the engine needs only ~3T clocks per block, a new block can be
//  accepted every NS clocks (NS >= 3T + 8 required for full throughput).
//
//  Interface: no back-pressure. Blocks must arrive as NS consecutive valid
//  symbols (gaps between blocks / inside a block are allowed). Output blocks are
//  NS contiguous symbols. out_nerr / out_fail are valid with out_last:
//      out_fail = 1 -> block uncorrectable (data NOT reliable)
//      out_nerr     -> number of corrected symbols when out_fail = 0
//  Latency (first in -> first out) = NS + 3T + 7 clocks.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module rs_decoder #(
    parameter TARGET = "FPGA",
    parameter M    = 8,
    parameter POLY = 285,
    parameter T    = 8,
    parameter NS   = 204,
    parameter FCR  = 0
) (
    input  wire                    clk,
    input  wire                    rst,

    input  wire                    in_valid,
    input  wire [M-1:0]            in_data,

    output reg                     out_valid,
    output reg  [M-1:0]            out_data,
    output reg                     out_first,
    output reg                     out_last,
    output reg  [$clog2(T+1):0]    out_nerr,
    output reg                     out_fail
);
    localparam NP  = 2 * T;
    localparam ORD = (1 << M) - 1;
    localparam [M-1:0] PL = POLY;
    localparam CW  = $clog2(NS + 1);
    localparam RW  = $clog2(3 * NS + 1);
    localparam NW  = $clog2(NS + 1) + 1;
    localparam DW  = $clog2(T + 1) + 1;

    // synthesis translate_off
    initial if (NS < 3 * T + 8)
        $display("rs_decoder WARNING: NS < 3T+8, full throughput not guaranteed");
    // synthesis translate_on

    // ------------------------------------------------------------------
    // GF(2^M) helpers
    // ------------------------------------------------------------------
    function [M-1:0] gmul;
        input [M-1:0] a, b;
        integer i; reg [M-1:0] r, x;
        begin
            r = 0; x = a;
            for (i = 0; i < M; i = i + 1) begin
                if (b[i]) r = r ^ x;
                x = {x[M-2:0], 1'b0} ^ (x[M-1] ? PL : {M{1'b0}});
            end
            gmul = r;
        end
    endfunction

    function [M-1:0] aexp;
        input integer e;
        integer i, ee; reg [M-1:0] r;
        begin
            ee = e % ORD; if (ee < 0) ee = ee + ORD;
            r = 1;
            for (i = 0; i < ee; i = i + 1) r = gmul(r, 2);
            aexp = r;
        end
    endfunction

    function [M-1:0] ginv;
        input [M-1:0] a;
        integer i; reg [M-1:0] r;
        begin
            r = 1;
            for (i = 0; i < ORD - 1; i = i + 1) r = gmul(r, a);
            ginv = (a == 0) ? {M{1'b0}} : r;
        end
    endfunction

    // inverse table as constant logic (no initial block: identical for FPGA and ASIC)
    wire [(ORD+1)*M-1:0] inv_flat;
    genvar gri;
    generate for (gri = 0; gri <= ORD; gri = gri + 1) begin : g_inv
        assign inv_flat[gri*M +: M] = ginv(gri);
    end endgenerate

    // ------------------------------------------------------------------
    // 1. input counter, ring buffer, syndromes
    // ------------------------------------------------------------------
    reg [CW-1:0] icnt;
    reg [RW-1:0] wptr;
    reg          syn_done;
    reg [M-1:0]  ring [0:3*NS-1];

    always @(posedge clk) begin
        syn_done <= 1'b0;
        if (rst) begin
            icnt <= 0; wptr <= 0;
        end else if (in_valid) begin
            ring[wptr] <= in_data;
            wptr <= (wptr == 3*NS - 1) ? {RW{1'b0}} : wptr + 1'b1;
            if (icnt == NS - 1) begin icnt <= 0; syn_done <= 1'b1; end
            else icnt <= icnt + 1'b1;
        end
    end

    reg [NP*M-1:0] S;                       // syndrome accumulators
    genvar j;
    generate
        for (j = 0; j < NP; j = j + 1) begin : g_syn
            localparam [M-1:0] AJ = aexp(FCR + j);
            always @(posedge clk)
                if (in_valid)
                    S[j*M +: M] <= ((icnt == 0) ? {M{1'b0}} : gmul(S[j*M +: M], AJ)) ^ in_data;
        end
    endgenerate

    // ------------------------------------------------------------------
    // 2. inversion-less Berlekamp-Massey + Omega
    // ------------------------------------------------------------------
    localparam B_IDLE = 2'd0, B_BM = 2'd1, B_OM = 2'd2, B_RDY = 2'd3;
    reg [1:0]       bst;
    reg [DW+3:0]    rcnt;
    reg [NP*M-1:0]  Sreg, sh;
    reg [T*M-1:0]   w;                       // delayed syndromes S[r-1] .. S[r-T]
    reg [(T+1)*M-1:0] lam, bb;
    reg [T*M-1:0]   om;
    reg [M-1:0]     gam;
    reg signed [9:0] kk;

    wire [(T+1)*M-1:0] wv = {w, sh[M-1:0]};

    reg [M-1:0] delta;
    reg [(T+1)*M-1:0] lam_n;
    integer a;
    always @* begin
        delta = 0;
        for (a = 0; a <= T; a = a + 1)
            delta = delta ^ gmul(lam[a*M +: M], wv[a*M +: M]);
        for (a = 0; a <= T; a = a + 1)
            lam_n[a*M +: M] = gmul(gam, lam[a*M +: M]) ^
                              ((a > 0) ? gmul(delta, bb[(a-1)*M +: M]) : {M{1'b0}});
    end

    // degree of lam (highest non-zero coefficient)
    reg [DW-1:0] lam_deg;
    always @* begin
        lam_deg = 0;
        for (a = 0; a <= T; a = a + 1)
            if (lam[a*M +: M] != 0) lam_deg = a;
    end

    wire load;                                // hand-off to the output pass

    always @(posedge clk) begin
        if (rst) begin
            bst <= B_IDLE; rcnt <= 0;
        end else case (bst)
            B_IDLE: if (syn_done) begin
                Sreg <= S; sh <= S; w <= 0;
                lam <= {{(T*M){1'b0}}, {{(M-1){1'b0}}, 1'b1}};
                bb  <= {{(T*M){1'b0}}, {{(M-1){1'b0}}, 1'b1}};
                gam <= 1; kk <= 0; rcnt <= 0; bst <= B_BM;
            end

            B_BM: begin
                lam <= lam_n;
                if (delta != 0 && kk >= 0) begin
                    bb  <= lam; gam <= delta; kk <= -kk - 1;
                end else begin
                    bb  <= bb << M; kk <= kk + 1;
                end
                w  <= (w << M) | sh[M-1:0];
                sh <= sh >> M;
                if (rcnt == NP - 1) begin
                    rcnt <= 0; bst <= B_OM;
                    sh <= Sreg; w <= 0;
                end else rcnt <= rcnt + 1'b1;
            end

            B_OM: begin
                om[rcnt*M +: M] <= delta;
                w  <= (w << M) | sh[M-1:0];
                sh <= sh >> M;
                if (rcnt == T - 1) bst <= B_RDY;
                else rcnt <= rcnt + 1'b1;
            end

            B_RDY: if (load) bst <= B_IDLE;
            default: bst <= B_IDLE;
        endcase
    end

    // ------------------------------------------------------------------
    // 3. Chien search + Forney, pipelined correction
    // ------------------------------------------------------------------
    reg              pa;                      // output pass active
    reg [CW-1:0]     pc;
    reg [RW-1:0]     rptr, rbase;
    assign load = (bst == B_RDY) && (!pa || pc == NS - 1);

    reg [(T+1)*M-1:0] ch_lam;
    reg [T*M-1:0]     ch_om;
    reg [M-1:0]       ch_xf;
    reg [DW-1:0]      ch_deg;

    localparam [M-1:0] XF_STEP = aexp(FCR);
    generate
        for (j = 0; j <= T; j = j + 1) begin : g_ch
            localparam [M-1:0] AJ = aexp(j);
            localparam [M-1:0] C0 = aexp(ORD - (((NS - 1) * j) % ORD));
            always @(posedge clk)
                if (load)    ch_lam[j*M +: M] <= gmul(lam[j*M +: M], C0);
                else if (pa) ch_lam[j*M +: M] <= gmul(ch_lam[j*M +: M], AJ);
        end
        for (j = 0; j < T; j = j + 1) begin : g_cho
            localparam [M-1:0] AJ = aexp(j);
            localparam [M-1:0] C0 = aexp(ORD - (((NS - 1) * j) % ORD));
            always @(posedge clk)
                if (load)    ch_om[j*M +: M] <= gmul(om[j*M +: M], C0);
                else if (pa) ch_om[j*M +: M] <= gmul(ch_om[j*M +: M], AJ);
        end
    endgenerate


    localparam [M-1:0] XF0 = aexp(ORD - (((NS - 1) * FCR) % ORD));

    always @(posedge clk) begin
        if (rst) begin
            pa <= 1'b0; pc <= 0; rptr <= 0; rbase <= 0; ch_xf <= 0; ch_deg <= 0;
        end else begin
            if (load) begin
                pa <= 1'b1; pc <= 0;
                rptr  <= rbase;
                rbase <= (rbase + NS >= 3*NS) ? {RW{1'b0}} : rbase + NS;
                ch_xf <= XF0;
                ch_deg <= lam_deg;
            end else if (pa) begin
                ch_xf <= gmul(ch_xf, XF_STEP);
                rptr  <= (rptr == 3*NS - 1) ? {RW{1'b0}} : rptr + 1'b1;
                if (pc == NS - 1) pa <= 1'b0;
                else pc <= pc + 1'b1;
            end
        end
    end

    // ring read (synchronous)
    reg [M-1:0] d1;
    always @(posedge clk) d1 <= ring[rptr];

    // evaluate sums
    reg [M-1:0] E, O, OMv;
    always @* begin
        E = 0; O = 0; OMv = 0;
        for (a = 0; a <= T; a = a + 1)
            if (a % 2 == 0) E = E ^ ch_lam[a*M +: M];
            else            O = O ^ ch_lam[a*M +: M];
        for (a = 0; a < T; a = a + 1)
            OMv = OMv ^ ch_om[a*M +: M];
    end

    // stage 1
    reg          v1, f1, l1, root1;
    reg [M-1:0]  O1, OM1, xf1;
    reg [DW-1:0] deg1;
    always @(posedge clk) begin
        v1 <= rst ? 1'b0 : pa;
        f1 <= (pc == 0); l1 <= (pc == NS - 1);
        root1 <= (E == O);
        O1 <= O; OM1 <= OMv; xf1 <= ch_xf; deg1 <= ch_deg;
    end

    // root counting / failure detection (stage 1 values)
    reg [NW-1:0] nroots;
    reg          bad;
    wire [NW-1:0] nr_now  = (f1 ? {NW{1'b0}} : nroots) + (root1 ? 1'b1 : 1'b0);
    wire          bad_now = (f1 ? 1'b0 : bad) | (root1 && (O1 == 0));
    always @(posedge clk) if (v1) begin nroots <= nr_now; bad <= bad_now; end

    // stage 2 : inversion ROM
    reg          v2, f2, l2, root2, fail2;
    reg [M-1:0]  inv2, OM2, xf2, d2;
    reg [DW-1:0] nerr2;
    always @(posedge clk) begin
        v2 <= rst ? 1'b0 : v1; f2 <= f1; l2 <= l1; root2 <= root1;
        inv2 <= inv_flat[O1*M +: M]; OM2 <= OM1; xf2 <= xf1; d2 <= d1;
        fail2 <= (nr_now != deg1) | bad_now;
        nerr2 <= deg1;
    end

    // stage 3 : Omega / Lambda_odd
    reg          v3, f3, l3, root3, fail3;
    reg [M-1:0]  t3, xf3, d3;
    reg [DW-1:0] nerr3;
    always @(posedge clk) begin
        v3 <= rst ? 1'b0 : v2; f3 <= f2; l3 <= l2; root3 <= root2;
        t3 <= gmul(OM2, inv2); xf3 <= xf2; d3 <= d2; fail3 <= fail2; nerr3 <= nerr2;
    end

    // stage 4 : x^-FCR factor
    reg          v4, f4, l4, root4, fail4;
    reg [M-1:0]  e4, d4;
    reg [DW-1:0] nerr4;
    always @(posedge clk) begin
        v4 <= rst ? 1'b0 : v3; f4 <= f3; l4 <= l3; root4 <= root3;
        e4 <= gmul(t3, xf3); d4 <= d3; fail4 <= fail3; nerr4 <= nerr3;
    end

    // stage 5 : apply correction
    always @(posedge clk) begin
        out_valid <= rst ? 1'b0 : v4;
        out_first <= f4;
        out_last  <= l4;
        out_data  <= d4 ^ (root4 ? e4 : {M{1'b0}});
        out_fail  <= fail4 & l4;
        out_nerr  <= l4 ? nerr4 : {(DW){1'b0}};
    end
endmodule
