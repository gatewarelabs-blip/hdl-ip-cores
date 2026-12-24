`timescale 1ns/1ps
// duc against reference building blocks (already verified on their own):
//  A) analytic check: constant baseband (A, B) must give out = A*cos - B*sin of the
//     reference NCO, within 3 LSB, once the CIC has settled;
//  B) bit-exact check: random baseband with random en gaps; the expected output is
//     computed from reference cic_interpolator + nco_dds instances with the same
//     rounding and saturation as the mixer. Also: ftw changes at run time.
module duc_chk #(parameter W = 16, parameter N = 3, parameter R = 8, parameter ITER = 16, parameter SEED = 3) (
    input wire clk, input wire rst, output reg done, output reg [31:0] errs
);
    localparam LAT = ITER + 2;
    reg [31:0] ftw = 32'h0123_4567;
    reg en = 0;
    reg signed [W-1:0] in_i = 0, in_q = 0;
    wire in_req, ov;
    wire signed [W-1:0] od;
    duc #(.W(W), .ITER(ITER), .CIC_N(N), .CIC_R(R)) dut (clk, rst, ftw, en, in_req, in_i, in_q, ov, od);

    // references
    wire rq1, rq2, cv1, cv2, nv;
    wire signed [W-1:0] rci, rcq, rcos, rsin;
    cic_interpolator #(.W(W), .N(N), .R(R), .OUT_W(W)) ref_i (clk, rst, en, rq1, in_i, cv1, rci);
    cic_interpolator #(.W(W), .N(N), .R(R), .OUT_W(W)) ref_q (clk, rst, en, rq2, in_q, cv2, rcq);
    nco_dds #(.PHW(32), .W(W), .PW(18), .ITER(ITER)) ref_nco (.clk(clk), .rst(rst), .en(en), .ftw(ftw), .poff(32'd0),
        .out_valid(nv), .cos_o(rcos), .sin_o(rsin));

    localparam NS = 9000;
    reg signed [W-1:0] ci_a [0:NS-1];
    reg signed [W-1:0] cq_a [0:NS-1];
    reg signed [W-1:0] cos_a [0:NS-1];
    reg signed [W-1:0] sin_a [0:NS-1];
    integer nci = 0, ncos = 0, nout = 0, k, phase = 0, nen = 0;
    integer errs_a = 0, errs_b = 0, maxdev = 0;
    integer exp_v, dev;
    integer mix, rnd;
    integer seedv;

    always @(posedge clk) begin
        if (cv1) begin ci_a[nci] = rci; cq_a[nci] = rcq; nci = nci + 1; end
        if (nv)  begin cos_a[ncos] = rcos; sin_a[ncos] = rsin; ncos = ncos + 1; end
        if (ov) begin
            mix = ci_a[nout] * cos_a[nout] - cq_a[nout] * sin_a[nout];
            rnd = (mix + (1 << (W - 2))) >>> (W - 1);
            if (rnd > (1 << (W - 1)) - 1) rnd = (1 << (W - 1)) - 1;
            if (rnd < -(1 << (W - 1)))    rnd = -(1 << (W - 1));
            if (phase == 1) begin
                if (od !== rnd) begin errs_b = errs_b + 1; if (errs_b < 5) $display("[R=%0d N=%0d] sample %0d got %0d exp %0d", R, N, nout, od, rnd); end
            end else if (phase == 0 && nout > 60 * R) begin
                // analytic: constant baseband (A,B)
                exp_v = ((3 << (W - 4)) * cos_a[nout] + (7 << (W - 5)) * sin_a[nout] + (1 << (W - 2))) >>> (W - 1);
                dev = od - exp_v; if (dev < 0) dev = -dev;
                if (dev > maxdev) maxdev = dev;
                if (dev > 3) errs_a = errs_a + 1;
            end
            nout = nout + 1;
        end
    end

    always @(negedge clk) if (!rst) begin
        en = (phase == 0) ? 1'b1 : (($random(seedv) & 3) != 0);
        if (in_req) begin
            if (phase == 0) begin in_i = 3 << (W - 4); in_q = -(7 << (W - 5)); end
            else begin in_i = $random(seedv); in_q = $random(seedv); end
        end
        if (en) nen = nen + 1;
    end

    initial begin
        done = 0; errs = 0; seedv = SEED; in_q = 0;
        wait (!rst);
        wait (nen >= 100 * R);           // phase 0: constant baseband, analytic check
        wait (nout >= 90 * R);
        phase = 1;                       // phase 1: random baseband, bit-exact check
        wait (nen >= 100 * R + 1500);
        ftw = 32'h5A5A_1357;             // run-time frequency change, still bit-exact
        wait (nen >= 100 * R + 3000);
        phase = 2; en = 0;
        repeat (4 * (ITER + 10)) @(posedge clk);
        $display("duc analytic max deviation = %0d LSB (R=%0d N=%0d)", maxdev, R, N);
        errs = errs_a + errs_b;
        if (nout < 3000) begin errs = errs + 1; $display("only %0d outputs", nout); end
        done = 1;
    end
endmodule

module tb_duc;
    reg clk = 0, rst = 1;
    always #5 clk = ~clk;
    wire [2:0] d; wire [31:0] e0, e1, e2;
    duc_chk #(.W(16), .N(3), .R(8),  .SEED(3)) c0 (clk, rst, d[0], e0);
    duc_chk #(.W(16), .N(4), .R(16), .SEED(5)) c1 (clk, rst, d[1], e1);
    duc_chk #(.W(14), .N(2), .R(4),  .ITER(14), .SEED(7)) c2 (clk, rst, d[2], e2);
    initial begin
        repeat (5) @(posedge clk); rst = 0;
        wait (&d);
        if ((e0|e1|e2) == 0) $display("TEST PASSED (duc: analytic tone check + bit-exact vs reference CIC/NCO, W=14/16, R=4/8/16, run-time ftw)");
        else $display("TEST FAILED (%0d %0d %0d)", e0, e1, e2);
        $finish;
    end
    initial begin #400000000; $display("TIMEOUT d=%b", d); $finish; end
endmodule
