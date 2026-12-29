// -----------------------------------------------------------------------------
// ldpc_decoder : layered normalised min-sum decoder for the (432, 216) QC-LDPC code of
//                ldpc_code.v. One edge per clock: small, not fast.
//
//  * Input: 432 LLRs, one per clock, 6-bit two's complement, positive = bit 0.
//    Decoding starts by itself and stops early when all checks are satisfied
//    (or after MAXIT iterations).
//  * Output: the 216 information bits, one per clock (out_last on the final one),
//    then stat_valid with stat_iter and stat_ok.
//  * Back-pressure: a bit is taken when out_valid and out_ready are both high; the output
//    holds otherwise. Tie out_ready to 1 if the receiver is always ready.
//  * About 2600 clocks per iteration.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module ldpc_decoder #(
    parameter TARGET = "FPGA",           // "FPGA" (block / distributed RAM) or "ASIC"
    parameter MAXIT  = 20                // 1 .. 255
) (
    input  wire              clk,
    input  wire              rst,
    input  wire              in_valid,
    input  wire signed [5:0] in_llr,
    output wire              in_ready,
    input  wire              out_ready,
    output reg               out_valid,
    output reg               out_data,
    output reg               out_first,
    output reg               out_last,
    output reg               stat_valid,
    output reg  [7:0]        stat_iter,
    output reg               stat_ok
);
    localparam [8:0] K = 216, N = 432;
    localparam [2:0] LOAD = 0, RD = 1, RWAIT = 2, WR = 3, OUT = 4, DONE = 5;
    reg [2:0] st;
    reg [8:0] n;
    reg [4:0] e, efirst;
    reg [5:0] i;
    reg [1:0] layer;
    reg [2:0] k, dc;                     // edge inside the check, check degree
    reg [7:0] it;
    reg       unsat;

    wire       last, diag;
    wire [2:0] col;
    wire [5:0] shift;
    ldpc_code u_code (.idx(e), .last(last), .diag(diag), .col(col), .shift(shift));

    wire [6:0]  pos  = {1'b0, i} + {1'b0, shift};
    wire [5:0]  pmod = (pos >= 7'd54) ? pos - 7'd54 : pos[5:0];
    wire [8:0]  bit_addr = col * 6'd54 + pmod;
    wire [10:0] msg_addr = e * 6'd54 + i;

    function [7:0] sat;
        input signed [9:0] v;
        sat = (v > 10'sd127) ? 8'sd127 : (v < -10'sd127) ? -8'sd127 : v[7:0];
    endfunction

    // memories: a-posteriori LLRs and check-to-bit messages
    reg signed [7:0] app [0:511];
    reg signed [5:0] msg [0:2047];
    reg signed [7:0] app_q;
    reg signed [5:0] msg_q;
    wire             adv = !out_valid || out_ready;   // output stage may move

    reg signed [7:0] a_r [0:7];          // values read for the current check
    reg signed [5:0] r_r [0:7];
    reg [8:0]        ad_r [0:7];
    reg              qs_r [0:7];
    reg [6:0]        m1, m2;
    reg [2:0]        midx;
    reg              sgn, par;

    reg        p_v, p_last;
    reg [2:0]  p_k;
    reg [8:0]  p_addr;

    assign in_ready = (st == LOAD) && !rst;
    wire take = in_valid && in_ready;

    wire signed [5:0] rold = (it == 8'd1) ? 6'sd0 : msg_q;
    wire signed [7:0] qv   = sat($signed(app_q) - $signed(rold));
    wire [6:0]        mag  = qv[7] ? -qv[6:0] : qv[6:0];

    // write-back values for edge k
    wire [6:0] sel = (k == midx) ? m2 : m1;
    wire [6:0] scl = sel - (sel >> 2);
    wire signed [5:0] cl = (scl > 7'd31) ? 6'sd31 : $signed(scl[5:0]);
    wire signed [5:0] rnew = (sgn ^ qs_r[k]) ? -cl : cl;
    wire signed [7:0] anew = sat($signed(a_r[k]) - $signed(r_r[k]) + $signed(rnew));

    wire signed [5:0] llr_s = (in_llr == -6'sd32) ? -6'sd31 : in_llr;
    wire              app_we = take || (st == WR);
    wire [8:0]        app_wa = take ? n : ad_r[k];
    wire signed [7:0] app_wd = take ? $signed(llr_s) : anew;
    wire [8:0]        app_ra = (st == OUT) ? n : bit_addr;
    reg  [10:0]       ma_r [0:7];
    always @(posedge clk) begin
        if (app_we) app[app_wa] <= app_wd;
        if (st != OUT || adv) app_q <= app[app_ra];
        if (st == WR) msg[ma_r[k]] <= rnew;
        msg_q <= msg[msg_addr];
    end

    reg o1, o1f, o1l;
    always @(posedge clk) begin
        p_v <= 1'b0;
        if (adv) begin
            o1 <= 1'b0; o1f <= 1'b0; o1l <= 1'b0;
            out_valid <= o1; out_first <= o1f; out_last <= o1l;
            out_data  <= app_q[7];
        end
        stat_valid <= 1'b0;

        // second half of a read: data are back from the RAMs
        if (p_v) begin
            a_r[p_k] <= app_q; r_r[p_k] <= rold; ad_r[p_k] <= p_addr; qs_r[p_k] <= qv[7];
            sgn <= sgn ^ qv[7];
            par <= par ^ app_q[7];
            if (mag < m1) begin m1 <= mag; m2 <= m1; midx <= p_k; end
            else if (mag < m2) m2 <= mag;
        end

        if (rst) begin
            st <= LOAD; n <= 0; p_v <= 1'b0; out_valid <= 1'b0; o1 <= 1'b0;
        end else begin
            case (st)
            LOAD: if (take) begin
                if (n == N - 1) begin
                    st <= RD; n <= 0; it <= 8'd1; unsat <= 1'b0; e <= 0; efirst <= 0; i <= 0; layer <= 0; k <= 0;
                    m1 <= 7'd127; m2 <= 7'd127; midx <= 3'd7; sgn <= 1'b0; par <= 1'b0;
                end else n <= n + 1'b1;
            end
            RD: begin
                p_v <= 1'b1; p_k <= k; p_addr <= bit_addr; p_last <= last;
                ma_r[k] <= msg_addr;
                if (last) begin dc <= k + 1'b1; st <= RWAIT; end
                else begin k <= k + 1'b1; e <= e + 1'b1; end
            end
            RWAIT: if (!p_v) begin
                if (par) unsat <= 1'b1;
                k <= 0; st <= WR;
            end
            WR: begin
                if (anew[7] != a_r[k][7]) unsat <= 1'b1;
                if (k != dc - 1'b1) k <= k + 1'b1;
                else begin
                    k <= 0; m1 <= 7'd127; m2 <= 7'd127; midx <= 3'd7; sgn <= 1'b0; par <= 1'b0;
                    if (i != 6'd53) begin i <= i + 1'b1; e <= efirst; st <= RD; end
                    else if (layer != 2'd3) begin
                        i <= 0; layer <= layer + 1'b1; e <= e + 1'b1; efirst <= e + 1'b1; st <= RD;
                    end else begin
                        st <= DONE;
                    end
                end
            end
            DONE: begin                  // end of an iteration
                if (!unsat || it >= MAXIT) begin
                    st <= OUT; n <= 0; stat_iter <= it; stat_ok <= !unsat;
                end else begin
                    it <= it + 1'b1; unsat <= 1'b0; i <= 0; layer <= 0; e <= 0; efirst <= 0; st <= RD;
                end
            end
            OUT: begin
                if (adv && n != K) begin
                    o1 <= 1'b1; o1f <= (n == 0); o1l <= (n == K - 1);
                    n <= n + 1'b1;
                end else if (n == K && !o1 && !out_valid) begin
                    stat_valid <= 1'b1; st <= LOAD; n <= 0;
                end
            end
            default: st <= LOAD;
            endcase
        end
    end
endmodule
