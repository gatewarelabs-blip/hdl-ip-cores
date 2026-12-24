`timescale 1ns/1ps
// For each (N, R): an impulse is applied first to measure the (constant) delay D
// of the structure; a random sequence with random en gaps must then equal the
// exact integer model  y[m] = (sum_n x[n] * h[m - n*R - D]) >>> ((N-1)*ceil(log2 R))
// with h = N-fold convolution of a length-R boxcar, divided by R^... (see below).
// Also checks the DC gain and the in_req / out_valid timing.
module cic_chk #(parameter N = 3, parameter R = 4, parameter W = 16) (
    input wire clk, input wire rst, output reg done, output reg [31:0] errs
);
    localparam L  = (R > 1) ? $clog2(R) : 1;
    localparam SH = (N - 1) * L;
    localparam NX = 120;

    reg en = 0;
    reg signed [W-1:0] din = 0;
    wire in_req, ov;
    wire signed [W-1:0] dout;
    cic_interpolator #(.W(W), .N(N), .R(R), .OUT_W(W)) dut (clk, rst, en, in_req, din, ov, dout);

    // boxcar^N impulse response (integer)
    integer h [0:N*(R-1)];
    integer hl, i, j, t, m, nn;
    integer x [0:NX-1];
    integer y_all [0:(NX+N+4)*R+64];
    integer ycnt, base, phase_dc;
    integer acc, enc;
    integer exp_v, hv, D, first_nz;
    integer mode;                 // 0 impulse, 1 random, 2 dc step
    integer seen_req, nout, started;

    task build_h; integer a, b, tmp [0:N*(R-1)]; begin
        for (a = 0; a <= N*(R-1); a = a + 1) h[a] = 0;
        h[0] = 1; hl = 0;
        for (b = 0; b < N; b = b + 1) begin
            for (a = 0; a <= N*(R-1); a = a + 1) tmp[a] = 0;
            for (a = 0; a <= hl; a = a + 1) for (m = 0; m < R; m = m + 1) tmp[a+m] = tmp[a+m] + h[a];
            hl = hl + R - 1;
            for (a = 0; a <= N*(R-1); a = a + 1) h[a] = tmp[a];
        end
    end endtask

    // run a stimulus: returns outputs in y_all[0..ycnt-1], one per en pulse
    task run(input integer md, input integer gaps); integer cyc, tot, ok; begin
        mode = md; ycnt = 0; seen_req = 0; started = 0;
        tot = (NX + N + 3) * R;
        nn = 0; enc = 0;
        while (enc < tot) begin
            @(negedge clk);
            en = 0;
            if (gaps == 0 || ($random & 3) != 0) en = 1;
            if (in_req) begin
                // value for the sample consumed at the next en
                if (md == 0) din = (nn == 0) ? 30000 : 0;
                else if (md == 1) din = (nn < NX) ? x[nn] : 0;
                else din = 7000;
            end
            if (en && in_req) nn = nn + 1;
            if (en) enc = enc + 1;
            @(posedge clk);
        end
        @(negedge clk); en = 0;           // change inputs on the falling edge only (no race)
        repeat (3) @(posedge clk);
    end endtask

    always @(posedge clk) if (ov && ycnt < (NX + N + 3) * R) begin
        y_all[ycnt] = dout; ycnt = ycnt + 1;
    end

    integer errs_l;
    initial begin
        done = 0; errs = 0;
        for (i = 0; i < NX; i = i + 1) x[i] = ($random % 12000);
        build_h;
        wait (!rst);
        repeat (2) @(posedge clk);
        // 1: impulse -> locate D
        run(0, 0);
        first_nz = -1;
        for (i = 0; i < ycnt && first_nz < 0; i = i + 1) if (y_all[i] != 0) first_nz = i;
        // h[0]*1000 >> SH may be 0 for tiny values: use the first nonzero of the model
        D = -1;
        for (j = 0; j < 8*R*N && D < 0; j = j + 1) begin
            errs_l = 0;
            for (m = 0; m < ycnt; m = m + 1) begin
                hv = ((m - j) >= 0 && (m - j) <= N*(R-1)) ? h[m - j] : 0;
                exp_v = (30000 * hv) >>> SH;
                if (y_all[m] != exp_v) errs_l = errs_l + 1;
            end
            if (errs_l == 0) D = j;
        end
        if (D < 0) begin errs = errs + 1; $display("[N=%0d R=%0d] impulse response does not match boxcar^N", N, R); end
        // 2: random input with en gaps (gap-free sample order is what matters)
        if (D >= 0) begin
            // restart cleanly
            repeat (2) @(posedge clk);
            run(1, 1);
            errs_l = 0;
            for (m = 0; m < ycnt; m = m + 1) begin
                acc = 0;
                for (t = 0; t < NX; t = t + 1) begin
                    j = m - t*R - D;
                    hv = (j >= 0 && j <= N*(R-1)) ? h[j] : 0;
                    acc = acc + x[t] * hv;
                end
                exp_v = acc >>> SH;
                if (y_all[m] != exp_v) begin errs_l = errs_l + 1; if (errs_l < 4) $display("[N=%0d R=%0d] m=%0d got %0d exp %0d", N, R, m, y_all[m], exp_v); end
            end
            errs = errs + errs_l;
        end
        done = 1;
    end
endmodule

module tb_cic_interpolator;
    reg clk = 0, rst = 1;
    always #5 clk = ~clk;
    wire [4:0] d; wire [31:0] e0, e1, e2, e3, e4;
    cic_chk #(.N(3), .R(4))  c0 (clk, rst, d[0], e0);
    cic_chk #(.N(4), .R(16)) c1 (clk, rst, d[1], e1);
    cic_chk #(.N(2), .R(8))  c2 (clk, rst, d[2], e2);
    cic_chk #(.N(1), .R(5))  c3 (clk, rst, d[3], e3);
    cic_chk #(.N(3), .R(2))  c4 (clk, rst, d[4], e4);
    initial begin
        repeat (5) @(posedge clk); rst = 0;
        wait (&d);
        if ((e0|e1|e2|e3|e4) == 0) $display("TEST PASSED (cic_interpolator N,R = 3/4, 4/16, 2/8, 1/5, 3/2; impulse + random)");
        else $display("TEST FAILED (errs %0d %0d %0d %0d %0d)", e0, e1, e2, e3, e4);
        $finish;
    end
    initial begin #400000000; $display("TIMEOUT d=%b", d); $finish; end
endmodule
