`timescale 1ns/1ps
// 1) scr_chk: DUT vs an independent bit-serial model, for several run-time configs
//             (additive / multiplicative scrambler / descrambler, LSB or MSB first,
//              several widths and polynomials, random valid gaps, sync reloads)
// 2) PRBS7 (802.11 polynomial, all-ones seed): known first bits + period 127
// 3) Round trips: additive with same seed, multiplicative with a WRONG descrambler
//    seed (self-synchronisation after L bits)
module scr_chk #(
    parameter DW = 8, parameter LMAX = 32, parameter [1:0] MODE = 0, parameter MSB = 0,
    parameter [31:0] TAPS = 32'h48, parameter [31:0] SEED = 32'h7F, parameter SYNC_EVERY = 0
) (
    input wire clk, input wire rst, output reg done, output reg [31:0] errs
);
    reg in_valid = 0, sync = 0;
    reg [DW-1:0] in_data = 0;
    wire out_valid;
    wire [DW-1:0] out_data;
    scrambler #(.DW(DW), .LMAX(LMAX), .TAPS(TAPS[LMAX-1:0]), .SEED(SEED[LMAX-1:0]), .MODE(MODE), .MSB_FIRST(MSB)) dut (
        .clk(clk), .rst(rst),
        .sync(sync), .in_valid(in_valid), .in_data(in_data), .out_valid(out_valid), .out_data(out_data));

    // reference model
    reg [31:0] ms;
    reg [DW-1:0] exp_q [0:1023];
    integer wr = 0, rd = 0, nsent = 0;
    task model_word(input [DW-1:0] w, input sy, output [DW-1:0] r);
        integer t, bi; reg fb, ib, ob;
        begin
            if (sy) ms = SEED;
            r = w;
            for (t = 0; t < DW; t = t + 1) begin
                bi = MSB ? (DW - 1 - t) : t;
                ib = w[bi];
                fb = ^(ms & TAPS & ((32'd1 << LMAX) - 1));
                ob = ib ^ fb;
                r[bi] = (MODE == 3) ? ib : ob;
                if (MODE == 0) ms = (ms << 1) | fb;
                if (MODE == 1) ms = (ms << 1) | ob;
                if (MODE == 2) ms = (ms << 1) | ib;
                ms = ms & ((32'd1 << LMAX) - 1);
                if (LMAX == 32) ms = ms;
            end
        end
    endtask

    integer n = 0;
    reg [DW-1:0] w, r;
    initial begin
        done = 0; errs = 0; ms = SEED;
        wait (!rst);
        repeat (400) begin
            @(negedge clk);
            if (($random & 3) == 0) in_valid = 0;
            else begin
                w = $random;
                sync = (SYNC_EVERY != 0) && (n % SYNC_EVERY == 0);
                in_valid = 1; in_data = w;
                model_word(w, sync, r);
                exp_q[wr % 1024] = r; wr = wr + 1;
                n = n + 1;
            end
        end
        @(negedge clk); in_valid = 0; sync = 0;
        repeat (5) @(negedge clk);
        done = 1;
    end

    always @(posedge clk) if (out_valid) begin
        if (out_data !== exp_q[rd % 1024]) begin
            errs = errs + 1;
            if (errs < 4) $display("[DW=%0d mode=%0d msb=%0d taps=%h] word %0d got %h exp %h", DW, MODE, MSB, TAPS, rd, out_data, exp_q[rd % 1024]);
        end
        rd = rd + 1;
    end
endmodule

module tb_scrambler;
    reg clk = 0, rst = 1;
    always #5 clk = ~clk;
    wire [6:0] d; wire [31:0] e0, e1, e2, e3, e4, e5, e6;

    scr_chk #(.DW(8),  .LMAX(7),  .MODE(0), .MSB(0), .TAPS(32'h48),     .SEED(32'h7F))                c0 (clk, rst, d[0], e0); // 802.11
    scr_chk #(.DW(16), .LMAX(15), .MODE(0), .MSB(1), .TAPS(32'h6000),   .SEED(32'h00A9), .SYNC_EVERY(8)) c1 (clk, rst, d[1], e1); // x^15+x^14+1, sync
    scr_chk #(.DW(32), .LMAX(31), .MODE(0), .MSB(0), .TAPS(32'h40000004), .SEED(32'h7FFFFFFF))          c2 (clk, rst, d[2], e2); // PRBS31
    scr_chk #(.DW(8),  .LMAX(23), .MODE(1), .MSB(0), .TAPS(32'h420000), .SEED(32'h123456))              c3 (clk, rst, d[3], e3); // V.34 scrambler
    scr_chk #(.DW(8),  .LMAX(23), .MODE(2), .MSB(0), .TAPS(32'h420000), .SEED(32'h0))                   c4 (clk, rst, d[4], e4); // V.34 descrambler
    scr_chk #(.DW(64), .LMAX(32), .MODE(1), .MSB(1), .TAPS(32'h80000100), .SEED(32'hDEADBEEF))          c5 (clk, rst, d[5], e5); // wide, multiplicative
    scr_chk #(.DW(4),  .LMAX(8),  .MODE(0), .MSB(0), .TAPS(32'hB8),     .SEED(32'h01))                  c6 (clk, rst, d[6], e6); // CCSDS-like 8-bit

    // ---------------- PRBS7 known sequence / period ----------------
    reg pv = 0; reg [7:0] pd = 0;
    wire pov; wire [7:0] pod;
    scrambler #(.DW(8), .LMAX(7), .TAPS(7'h48), .SEED(7'h7F), .MODE(0), .MSB_FIRST(0)) prbs (.clk(clk), .rst(rst),
        .sync(1'b0), .in_valid(pv), .in_data(pd), .out_valid(pov), .out_data(pod));
    reg [0:1015] pbits;      // 127 bytes -> 1016 bits, time order
    integer pn = 0, pb;
    always @(posedge clk) if (pov && pn < 127) begin
        for (pb = 0; pb < 8; pb = pb + 1) pbits[pn*8 + pb] = pod[pb];      // LSB first in time
        pn = pn + 1;
    end

    // ---------------- round trips ----------------
    reg rv = 0; reg [15:0] rdta = 0;
    wire sv, dv_; wire [15:0] sd, dd;
    reg [31:0] seed_d = 32'h5A5A5A;
    scrambler #(.DW(16), .LMAX(23), .TAPS(23'h210000), .SEED(23'h1ABCDE), .MODE(1), .MSB_FIRST(0)) rs  (.clk(clk), .rst(rst),
        .sync(1'b0), .in_valid(rv), .in_data(rdta), .out_valid(sv), .out_data(sd));
    scrambler #(.DW(16), .LMAX(23), .TAPS(23'h210000), .SEED(23'h5A5A5A), .MODE(2), .MSB_FIRST(0)) rds (.clk(clk), .rst(rst),
        .sync(1'b0), .in_valid(sv), .in_data(sd), .out_valid(dv_), .out_data(dd));
    reg [15:0] rq [0:255]; integer rw = 0, rr = 0, rerr = 0;
    always @(posedge clk) if (dv_) begin
        // 23 bits of memory -> first two 16-bit words may be wrong, the rest must match
        if (rr >= 2 && dd !== rq[rr]) rerr = rerr + 1;
        rr = rr + 1;
    end

    // additive round trip with identical seeds
    reg [31:0] av_dummy;
    wire sv2, dv2; wire [31:0] sd2, dd2; reg av = 0; reg [31:0] adta = 0; reg [31:0] aq [0:255]; integer aw = 0, ar = 0, aerr = 0;
    scrambler #(.DW(32), .LMAX(31), .TAPS(31'h40000004), .SEED(31'h2468ACE), .MODE(0), .MSB_FIRST(0)) as_ (.clk(clk), .rst(rst),
        .sync(1'b0), .in_valid(av), .in_data(adta), .out_valid(sv2), .out_data(sd2));
    scrambler #(.DW(32), .LMAX(31), .TAPS(31'h40000004), .SEED(31'h2468ACE), .MODE(0), .MSB_FIRST(0)) ads (.clk(clk), .rst(rst),
        .sync(1'b0), .in_valid(sv2), .in_data(sd2), .out_valid(dv2), .out_data(dd2));
    always @(posedge clk) if (dv2) begin
        if (dd2 !== aq[ar]) aerr = aerr + 1;
        ar = ar + 1;
    end

    integer i, p, q, per, errors, mism, ones;
    initial begin
        errors = 0;
        repeat (6) @(posedge clk); rst = 0;
        // stimulus for PRBS (zeros) and round trips
        for (i = 0; i < 127; i = i + 1) begin @(negedge clk); pv = 1; pd = 0; end
        @(negedge clk); pv = 0;
        for (i = 0; i < 100; i = i + 1) begin
            @(negedge clk); rv = 1; rdta = $random; rq[rw] = rdta; rw = rw + 1;
            av = 1; adta = $random; aq[aw] = adta; aw = aw + 1;
        end
        @(negedge clk); rv = 0; av = 0;
        wait (&d);
        repeat (10) @(posedge clk);

        // PRBS7: first 16 bits of the 802.11 sequence for the all-ones seed
        if (pbits[0:15] !== 16'b0000111011110010) begin errors = errors + 1; $display("PRBS7 head %b", pbits[0:15]); end
        // period exactly 127 (maximal length)
        per = 0;
        for (p = 1; p < 127 && per == 0; p = p + 1) begin
            mism = 0;
            for (q = 0; q + p < 1016; q = q + 1) if (pbits[q] !== pbits[q+p]) mism = 1;
            if (!mism) per = p;
        end
        if (per != 0) begin errors = errors + 1; $display("PRBS7 period %0d < 127", per); end
        for (q = 0; q + 127 < 1016; q = q + 1) if (pbits[q] !== pbits[q+127]) begin errors = errors + 1; q = 2000; end
        ones = 0; for (q = 0; q < 127; q = q + 1) ones = ones + pbits[q];
        if (ones != 64) begin errors = errors + 1; $display("PRBS7 ones in period = %0d (expected 64)", ones); end

        if (rerr != 0) begin errors = errors + 1; $display("multiplicative round trip errors %0d", rerr); end
        if (aerr != 0) begin errors = errors + 1; $display("additive round trip errors %0d", aerr); end

        if (errors == 0 && (e0|e1|e2|e3|e4|e5|e6) == 0)
            $display("TEST PASSED (scrambler, 7 configs + PRBS7 + round trips)");
        else
            $display("TEST FAILED (%0d; chk errs %0d %0d %0d %0d %0d %0d %0d)", errors, e0, e1, e2, e3, e4, e5, e6);
        $finish;
    end
    initial begin #20000000; $display("TIMEOUT d=%b", d); $finish; end
endmodule
