// -----------------------------------------------------------------------------
// mlkem_poly : polynomial engine of the ML-KEM core.
//
//  * Eight polynomial slots in two banks. Coefficient n of a polynomial is in bank
//    ^n (parity of n) at address n/2. The two operands of every NTT butterfly differ
//    in one index bit, so they are always in different banks: one butterfly per clock
//    with two simple two-port RAMs.
//  * Commands (pulse go with cmd, wait for done):
//      NTT, INTT  in place on slot_d (the INTT halves at every layer, so it needs
//                 no extra pass for the factor 1/128)
//      BMUL       slot_d = (zero ? 0 : slot_d) + slot_a x slot_b, in the NTT domain
//      LOAD       256 values of d bits from the word stream, decompressed
//      CBD        centred binomial samples (eta) from the word stream
//      REJ        uniform samples by rejection (SampleNTT) from the word stream
//      STORE      slot_d compressed to d bits, to the output word stream
//      WIPE       clear all slots
//    LOAD/CBD/REJ write (mode 0), add (mode 1) or subtract the old value from the
//    new one (mode 2). bad is set if a 12-bit value of 3329 or more is loaded.
//  * Every command except REJ takes a fixed number of clocks. REJ works only on the
//    public matrix seed.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module mlkem_poly (
    input  wire        clk,
    input  wire        rst,
    input  wire        go,
    input  wire [2:0]  cmd,
    input  wire [2:0]  slot_a,
    input  wire [2:0]  slot_b,
    input  wire [2:0]  slot_d,
    input  wire [1:0]  mode,
    input  wire [3:0]  d,
    input  wire        eta3,        // CBD: 0 = eta 2, 1 = eta 3
    input  wire        zero,        // BMUL: ignore the old accumulator
    output reg         done,
    output reg         bad,         // sticky until the next go
    input  wire        w_valid,
    output wire        w_ready,
    input  wire [63:0] w_data,
    output reg         o_valid,
    output reg  [63:0] o_data
);
    localparam [2:0] NTT = 0, INTT = 1, BMUL = 2, LOAD = 3, CBD = 4, REJ = 5, STORE = 6, WIPE = 7;
    localparam [12:0] Q = 13'd3329;

    function [11:0] madd;
        input [11:0] x, y;
        reg [12:0] s;
        begin
            s = x + y;
            madd = (s >= Q) ? s - Q : s;
        end
    endfunction
    function [11:0] msub;
        input [11:0] x, y;
        msub = (x >= y) ? x - y : x + Q - y;
    endfunction
    function [11:0] half;
        input [11:0] x;
        reg [12:0] s;
        begin
            s = x[0] ? x + Q : {1'b0, x};
            half = s[12:1];
        end
    endfunction

    reg       run;
    reg [2:0] op;
    wire is_ntt   = run && (op == NTT || op == INTT);
    wire is_bmul  = run && (op == BMUL);
    wire is_fill  = run && (op == LOAD || op == CBD || op == REJ);
    wire is_store = run && (op == STORE);
    wire is_wipe  = run && (op == WIPE);
    wire inv = (op == INTT);

    // ---------------------------------------------------------------- memories
    reg         we0, we1;
    reg  [9:0]  wa0, wa1, ra0, ra1;
    reg  [11:0] wd0, wd1;
    wire [11:0] q0, q1;
    mlkem_ram #(.AW(10), .DW(12)) u_bank0 (.clk(clk), .we(we0), .waddr(wa0), .wdata(wd0), .raddr(ra0), .rdata(q0));
    mlkem_ram #(.AW(10), .DW(12)) u_bank1 (.clk(clk), .we(we1), .waddr(wa1), .wdata(wd1), .raddr(ra1), .rdata(q1));

    reg  [6:0]  zaddr;
    wire [11:0] zq;
    mlkem_zeta u_zeta (.clk(clk), .addr(zaddr), .z(zq));

    // ---------------------------------------------------------------- multipliers
    reg  [11:0] m0a, m0b, m1a, m1b, m1c, m2a, m2b, m3a, m3b, m4a, m4b;
    wire [11:0] r0, r1, r2, r3, r4;
    wire [12:0] quo1;
    wire [23:0] raw1;
    mlkem_modmul u_m0 (.clk(clk), .a(m0a), .b(m0b), .c(12'd0), .rem(r0), .quo(), .raw());
    mlkem_modmul u_m1 (.clk(clk), .a(m1a), .b(m1b), .c(m1c),   .rem(r1), .quo(quo1), .raw(raw1));
    mlkem_modmul u_m2 (.clk(clk), .a(m2a), .b(m2b), .c(12'd0), .rem(r2), .quo(), .raw());
    mlkem_modmul u_m3 (.clk(clk), .a(m3a), .b(m3b), .c(12'd0), .rem(r3), .quo(), .raw());
    mlkem_modmul u_m4 (.clk(clk), .a(m4a), .b(m4b), .c(12'd0), .rem(r4), .quo(), .raw());

    // ---------------------------------------------------------------- NTT / INTT
    reg [2:0]  layer;                       // len = 2^layer, 1..7
    reg [7:0]  bf;                          // butterfly 0..127, bit 7 = layer issued
    wire       n_issue = is_ntt && !bf[7];
    wire [7:0] lomask  = (8'd1 << layer) - 8'd1;
    wire [7:0] group   = {1'b0, bf[6:0]} >> layer;
    wire [7:0] ja      = ((group << 1) << layer) | ({1'b0, bf[6:0]} & lomask);
    wire [7:0] jb      = ja | (8'd1 << layer);
    wire       pa      = ^ja;
    wire [8:0] zfwd    = (9'd128 >> layer) + group;
    wire [8:0] zinv    = (9'd256 >> layer) - 9'd1 - group;

    reg [9:0]  nv;                          // valid, delayed
    reg [6:0]  ia [1:9], ib [1:9];          // bank addresses of the two operands, delayed
    reg [9:1]  pd;                          // parity of the first operand, delayed
    reg [11:0] u_r, v_r, z_r;
    reg [11:0] ud [0:5];
    reg [11:0] wu, wv;
    integer k;
    always @(posedge clk) begin
        nv <= rst ? 10'd0 : {nv[8:0], n_issue};
        ia[1] <= ja[7:1]; ib[1] <= jb[7:1]; pd[1] <= pa;
        for (k = 2; k <= 9; k = k + 1) begin ia[k] <= ia[k-1]; ib[k] <= ib[k-1]; pd[k] <= pd[k-1]; end
        u_r <= pd[1] ? q1 : q0;
        v_r <= pd[1] ? q0 : q1;
        z_r <= zq;
        ud[0] <= inv ? madd(u_r, v_r) : u_r;
        for (k = 1; k < 6; k = k + 1) ud[k] <= ud[k-1];
        wu <= inv ? half(ud[5]) : madd(ud[5], r0);
        wv <= inv ? half(r0)    : msub(ud[5], r0);
    end
    wire ntt_busy = |nv;
    wire ntt_end  = is_ntt && bf[7] && !ntt_busy;

    // ---------------------------------------------------------------- BMUL
    reg [7:0]  pr;                          // coefficient pair, bit 7 = all issued
    reg [1:0]  ph;                          // read a, read b, read accumulator
    wire       b_issue = is_bmul && !pr[7];
    reg        bv0;                         // operands latched: multiply now
    reg [12:1] bv;
    reg        v13;
    reg [6:0]  bi0;
    reg [6:0]  bi [1:13];
    reg [11:0] a_0, a_1, b_0, b_1;          // coefficient 2i and 2i+1 of the two operands
    reg [11:0] acc0d [1:6], acc1d [1:7];
    reg [11:0] gam [1:6];
    reg [11:0] s0 [7:12], s1 [8:13];
    reg [11:0] t1, w0r;
    wire       pib = ^pr[6:0];
    wire       p0i = ^bi0;
    wire [11:0] acc0 = zero ? 12'd0 : (p0i ? q1 : q0);
    wire [11:0] acc1 = zero ? 12'd0 : (p0i ? q0 : q1);
    always @(posedge clk) begin
        if (b_issue && ph == 2'd1) begin a_0 <= pib ? q1 : q0; a_1 <= pib ? q0 : q1; end
        if (b_issue && ph == 2'd2) begin b_0 <= pib ? q1 : q0; b_1 <= pib ? q0 : q1; bi0 <= pr[6:0]; end
        bv0 <= !rst && b_issue && ph == 2'd2;
        bv  <= rst ? 12'd0 : {bv[11:1], bv0};
        v13 <= !rst && bv[12];
        bi[1] <= bi0;
        for (k = 2; k <= 13; k = k + 1) bi[k] <= bi[k-1];
        acc0d[1] <= acc0; acc1d[1] <= acc1;
        for (k = 2; k <= 6; k = k + 1) acc0d[k] <= acc0d[k-1];
        for (k = 2; k <= 7; k = k + 1) acc1d[k] <= acc1d[k-1];
        // gamma of pair i is +/- zeta[64 + i/2]; zq holds it in the multiply cycle
        gam[1] <= bi0[0] ? msub(12'd0, zq) : zq;
        for (k = 2; k <= 6; k = k + 1) gam[k] <= gam[k-1];
        // cycle 6: a0*b0, a0*b1, a1*b0 are ready, a1*b1 goes into the gamma multiplier
        s0[7] <= madd(acc0d[6], r0);
        for (k = 8; k <= 12; k = k + 1) s0[k] <= s0[k-1];
        t1    <= madd(r2, r3);
        s1[8] <= madd(t1, acc1d[7]);
        for (k = 9; k <= 13; k = k + 1) s1[k] <= s1[k-1];
        w0r <= madd(s0[12], r4);                // cycle 12: a1*b1*gamma is ready
    end
    wire bmul_busy = bv0 || |bv || v13;
    wire bmul_end  = is_bmul && pr[7] && !bmul_busy;

    // ---------------------------------------------------------------- LOAD / CBD / REJ
    reg [87:0] res;                         // bit reservoir
    reg [6:0]  cnt;
    reg [8:0]  nf;                          // values issued, 256 = complete
    reg        second;                      // REJ: second candidate of a 24-bit group
    reg [11:0] held;
    wire [4:0] take_w = (op == LOAD) ? {1'b0, d} : (op == CBD) ? (eta3 ? 5'd6 : 5'd4) : 5'd24;
    wire       want   = is_fill && !nf[8];
    wire       short_ = (cnt < {2'b0, take_w});
    assign w_ready = want && !second && short_;
    wire       use_bits = want && !second && !short_;

    wire [2:0] cx = eta3 ? res[0] + res[1] + res[2] : res[0] + res[1];
    wire [2:0] cy = eta3 ? res[3] + res[4] + res[5] : res[2] + res[3];
    wire [11:0] raw_v = res[11:0] & ((12'd1 << d) - 12'd1);
    wire [11:0] ld_v  = (d == 4'd12) ? res[11:0] : raw_v;
    wire        over  = (ld_v >= 12'd3329);

    reg         f_valid;
    reg  [11:0] f_val;
    always @* begin
        f_valid = 1'b0; f_val = 12'd0;
        if (op == REJ) begin
            f_val   = second ? held : res[11:0];
            f_valid = (second ? want : use_bits) && (f_val < 12'd3329);
        end else if (op == CBD) begin
            f_valid = use_bits;
            f_val   = msub({9'd0, cx}, {9'd0, cy});
        end else begin
            f_valid = use_bits;
            f_val   = (d == 4'd12 && over) ? ld_v - 12'd3329 : ld_v;
        end
    end
    wire f_push = is_fill && f_valid;
    wire decomp = (op == LOAD) && (d != 4'd12);

    reg [8:1] fv;
    reg [7:0] fn [1:8];
    reg [11:0] fval7;
    wire [23:0] dec_sh = raw1 >> d;
    always @(posedge clk) begin
        if (go) begin
            res <= 88'd0; cnt <= 7'd0; nf <= 9'd0; second <= 1'b0; bad <= 1'b0;
        end else begin
            if (w_ready && w_valid) begin
                res <= res | ({24'd0, w_data} << cnt);
                cnt <= cnt + 7'd64;
            end else if (use_bits) begin
                res <= res >> take_w;
                cnt <= cnt - {2'b0, take_w};
            end
            if (op == REJ && use_bits) begin second <= 1'b1; held <= res[23:12]; end
            else if (second) second <= 1'b0;
            if (f_push) nf <= nf + 9'd1;
            if (is_fill && op == LOAD && d == 4'd12 && use_bits && over) bad <= 1'b1;
        end
        fv <= rst ? 8'd0 : {fv[7:1], f_push};
        fn[1] <= nf[7:0];
        for (k = 2; k <= 8; k = k + 1) fn[k] <= fn[k-1];
        fval7 <= decomp ? dec_sh[11:0] : raw1[11:0];       // cycle 6: value out of multiplier 1
    end
    wire pf = ^fn[7];                                       // cycle 7: read the old value
    wire pf8 = ^fn[8];                                      // cycle 8: combine and write
    wire [11:0] fold = pf8 ? q1 : q0;
    reg  [11:0] fval8;
    always @(posedge clk) fval8 <= fval7;
    wire [11:0] fnew = (mode == 2'd1) ? madd(fold, fval8) : (mode == 2'd2) ? msub(fval8, fold) : fval8;
    wire fill_busy = |fv;
    wire fill_end  = is_fill && nf[8] && !fill_busy;

    // ---------------------------------------------------------------- STORE
    reg [8:0]  ns;
    wire       s_issue = is_store && !ns[8];
    reg [7:1]  sv;
    reg        sp1;
    reg [75:0] pk;
    reg [6:0]  pc;
    wire [11:0] sdata = sp1 ? q1 : q0;
    wire [11:0] sval  = (d == 4'd12) ? raw1[11:0] : quo1[11:0] & ((12'd1 << d) - 12'd1);
    wire [75:0] pk_n  = pk | ({64'd0, sval} << pc);
    wire [6:0]  pc_n  = pc + {3'd0, d};
    always @(posedge clk) begin
        sv  <= rst ? 7'd0 : {sv[6:1], s_issue};
        sp1 <= ^ns[7:0];
        o_valid <= 1'b0;
        if (go) begin ns <= 9'd0; pk <= 76'd0; pc <= 7'd0; end
        else begin
            if (s_issue) ns <= ns + 9'd1;
            if (sv[7]) begin
                if (pc_n >= 7'd64) begin
                    o_valid <= 1'b1; o_data <= pk_n[63:0];
                    pk <= pk_n >> 64; pc <= pc_n - 7'd64;
                end else begin
                    pk <= pk_n; pc <= pc_n;
                end
            end
        end
    end
    wire store_busy = |sv || o_valid;
    wire store_end  = is_store && ns[8] && !store_busy;

    // ---------------------------------------------------------------- control
    reg [10:0] nw;
    wire wipe_end = is_wipe && nw[10];
    always @(posedge clk) begin
        done <= 1'b0;
        if (rst) begin
            run <= 1'b0; op <= NTT; bf <= 8'd0; layer <= 3'd7; pr <= 8'd0; ph <= 2'd0; nw <= 11'd0;
        end else if (go) begin
            run <= 1'b1; op <= cmd;
            bf <= 8'd0; layer <= (cmd == INTT) ? 3'd1 : 3'd7;
            pr <= 8'd0; ph <= 2'd0; nw <= 11'd0;
        end else if (run) begin
            if (n_issue) bf <= bf + 8'd1;
            if (ntt_end) begin
                if (layer == (inv ? 3'd7 : 3'd1)) begin run <= 1'b0; done <= 1'b1; end
                else begin layer <= inv ? layer + 3'd1 : layer - 3'd1; bf <= 8'd0; end
            end
            if (b_issue) begin
                if (ph == 2'd2) begin ph <= 2'd0; pr <= pr + 8'd1; end
                else ph <= ph + 2'd1;
            end
            if (is_wipe && !nw[10]) nw <= nw + 11'd1;
            if (bmul_end || fill_end || store_end || wipe_end) begin run <= 1'b0; done <= 1'b1; end
        end
    end

    // ---------------------------------------------------------------- port multiplexers
    wire [6:0]  ib9   = ib[9];
    wire [6:0]  ia9   = ia[9];
    wire [11:0] gam6  = gam[6];
    wire [6:0]  bi13  = bi[13];
    wire [11:0] s113  = s1[13];
    wire [7:0]  fn7   = fn[7];
    wire [7:0]  fn8   = fn[8];
    always @* begin
        ra0 = {slot_d, 7'd0}; ra1 = {slot_d, 7'd0};
        we0 = 1'b0; we1 = 1'b0;
        wa0 = 10'd0; wa1 = 10'd0; wd0 = 12'd0; wd1 = 12'd0;
        zaddr = 7'd0;
        m0a = 12'd0; m0b = 12'd0; m1a = 12'd0; m1b = 12'd0; m1c = 12'd0;
        m2a = 12'd0; m2b = 12'd0; m3a = 12'd0; m3b = 12'd0; m4a = 12'd0; m4b = 12'd0;
        case (op)
        NTT, INTT: begin
            ra0 = {slot_d, pa ? jb[7:1] : ja[7:1]};
            ra1 = {slot_d, pa ? ja[7:1] : jb[7:1]};
            zaddr = inv ? zinv[6:0] : zfwd[6:0];
            m0a = inv ? msub(v_r, u_r) : v_r;
            m0b = z_r;
            we0 = run && nv[8]; we1 = run && nv[8];           // nv[8] = 9 clocks after issue
            wa0 = {slot_d, pd[9] ? ib9 : ia9};
            wa1 = {slot_d, pd[9] ? ia9 : ib9};
            wd0 = pd[9] ? wv : wu;
            wd1 = pd[9] ? wu : wv;
        end
        BMUL: begin
            ra0 = {(ph == 2'd0) ? slot_a : (ph == 2'd1) ? slot_b : slot_d, pr[6:0]};
            ra1 = ra0;
            zaddr = {1'b1, pr[6:1]};                          // read in phase 2, ready next clock
            m0a = a_0; m0b = b_0;
            m1a = a_1; m1b = b_1;
            m2a = a_0; m2b = b_1;
            m3a = a_1; m3b = b_0;
            m4a = r1;  m4b = gam6;
            we0 = v13; we1 = v13;
            wa0 = {slot_d, bi13}; wa1 = {slot_d, bi13};
            wd0 = (^bi13) ? s113 : w0r;
            wd1 = (^bi13) ? w0r : s113;
        end
        LOAD, CBD, REJ: begin
            m1a = f_val;
            m1b = decomp ? 12'd3329 : 12'd1;
            m1c = decomp ? (12'd1 << d) >> 1 : 12'd0;
            ra0 = {slot_d, fn7[7:1]};
            ra1 = ra0;
            we0 = fv[8] && !pf8;
            we1 = fv[8] && pf8;
            wa0 = {slot_d, fn8[7:1]}; wa1 = wa0;
            wd0 = fnew; wd1 = fnew;
        end
        STORE: begin
            ra0 = {slot_d, ns[7:1]};
            ra1 = ra0;
            m1a = sdata;
            m1b = (d == 4'd12) ? 12'd1 : (12'd1 << d);
            m1c = (d == 4'd12) ? 12'd0 : 12'd1664;
        end
        WIPE: begin
            we0 = run && !nw[10]; we1 = we0;
            wa0 = nw[9:0]; wa1 = nw[9:0];
        end
        endcase
    end
endmodule
