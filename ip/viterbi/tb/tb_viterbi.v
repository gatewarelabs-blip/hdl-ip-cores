`timescale 1ns/1ps
// encoder -> BPSK/AWGN channel (3-bit soft quantiser) -> (de)puncturing -> decoder
//   MODE 0 : noise free, rate 1/2
//   MODE 1 : AWGN, rate 1/2
//   MODE 2 : noise free, rate 3/4 (puncture pattern x0 y0 y1 x2) - tests erasure inputs
//   MODE 3 : AWGN, rate 3/4
module vit_chk #(
    parameter MODE = 0, parameter NB = 4000, parameter real SIGMA = 0.0,
    parameter K = 7, parameter DEPTH = 64, parameter SW = 3, parameter OUT_INV = 0
) (
    input wire clk, input wire rst, output reg done, output real ber, output real ber_unc, output reg [31:0] errs
);
    localparam NTOT = NB + DEPTH + K + 4;
    localparam FLUSH = DEPTH;
    localparam PUNCT = (MODE >= 2);
    localparam MAXS = (1 << SW) - 1;
    localparam real PI = 3.14159265358979;

    reg in_valid = 0, in_bit = 0;
    wire ev, c0, c1;
    conv_encoder #(.K(K), .OUT_INV(OUT_INV)) enc (.clk(clk), .rst(rst), .in_valid(in_valid),
                                                   .in_bit(in_bit), .out_valid(ev), .c0(c0), .c1(c1));

    reg [SW-1:0] s0 = 0, s1 = 0;
    reg e0 = 0, e1 = 0, dv = 0;
    wire ov, obit;
    viterbi_decoder #(.K(K), .SW(SW), .DEPTH(DEPTH), .OUT_INV(OUT_INV)) dec (
        .clk(clk), .rst(rst), .in_valid(dv), .in_s0(s0), .in_s1(s1), .in_e0(e0), .in_e1(e1),
        .out_valid(ov), .out_bit(obit));

    reg [0:0] bits [0:NTOT-1];
    integer sent = 0, nsym = 0, oc = 0, unc = 0, cb0, cb1;
    real u1, u2, g, y0, y1;

    function real gauss(input real sg);
        begin
            u1 = (({$random} & 32'h7FFFFFFF) + 1) / 2147483648.0;
            u2 = ({$random} & 32'h7FFFFFFF) / 2147483648.0;
            gauss = sg * $sqrt(-2.0 * $ln(u1)) * $cos(2.0 * PI * u2);
        end
    endfunction

    function [SW-1:0] quant(input real y);
        integer q;
        begin
            q = $rtoi($floor((y + 1.5) / 3.0 * (MAXS + 1)));
            if (q < 0) q = 0;
            if (q > MAXS) q = MAXS;
            quant = q;
        end
    endfunction

    integer i;
    initial begin
        done = 0; errs = 0; ber = 0.0; ber_unc = 0.0;
        for (i = 0; i < NTOT; i = i + 1) bits[i] = (i < NB) ? ({$random} & 1) : 1'b0;
    end

    // source
    always @(negedge clk) if (!rst) begin
        if (sent < NTOT) begin in_valid = 1; in_bit = bits[sent]; sent = sent + 1; end
        else in_valid = 0;
    end

    // channel
    always @(posedge clk) if (!rst) begin
        dv <= ev;
        if (ev) begin
            y0 = (c0 ? 1.0 : -1.0) + gauss(SIGMA);
            y1 = (c1 ? 1.0 : -1.0) + gauss(SIGMA);
            s0 <= quant(y0); s1 <= quant(y1);
            e0 <= PUNCT && (nsym % 3 == 1);
            e1 <= PUNCT && (nsym % 3 == 2);
            if (nsym < NB && ((y0 > 0) !== (c0 ^ 1'b0)) && !(PUNCT && nsym % 3 == 1)) unc = unc + 1;
            nsym = nsym + 1;
        end
    end

    // checker
    always @(posedge clk) if (!rst && ov) begin
        if (oc < NB && obit !== bits[oc]) errs = errs + 1;
        oc = oc + 1;
    end

    initial begin
        wait (!rst);
        wait (oc >= NB);
        ber = errs / (NB * 1.0);
        ber_unc = unc / (NB * 1.0);
        repeat (3) @(posedge clk);
        done = 1;
    end
endmodule

module tb_viterbi;
    reg clk = 0, rst = 1;
    always #5 clk = ~clk;
    wire [3:0] d; real b0, b1, b2, b3, u0, u1, u2, u3; wire [31:0] e0, e1, e2, e3;

    vit_chk #(.MODE(0), .NB(3000))                    k0 (clk, rst, d[0], b0, u0, e0);
    vit_chk #(.MODE(1), .NB(30000), .SIGMA(0.708))    k1 (clk, rst, d[1], b1, u1, e1);   // Eb/N0 = 3 dB
    vit_chk #(.MODE(2), .NB(3000))                    k2 (clk, rst, d[2], b2, u2, e2);
    vit_chk #(.MODE(3), .NB(30000), .SIGMA(0.459))    k3 (clk, rst, d[3], b3, u3, e3);   // Eb/N0 = 5 dB, rate 3/4

    integer fail = 0;
    initial begin
        repeat (5) @(posedge clk); rst = 0;
        fork : w
            begin wait (&d); disable w; end
            begin #200000000; $display("TIMEOUT"); disable w; end
        join
        $display("rate 1/2 clean      : %0d errors", e0);
        $display("rate 1/2 Eb/N0=3dB  : BER = %e   (uncoded ch. bit errors ~ %e)", b1, u1);
        $display("rate 3/4 clean      : %0d errors", e2);
        $display("rate 3/4 Eb/N0=5dB  : BER = %e   (uncoded ch. bit errors ~ %e)", b3, u3);
        if (!(&d)) fail = 1;
        if (e0 != 0 || e2 != 0) fail = 1;
        if (b1 > 3.0e-3 || b1 > u1 / 8.0) fail = 1;
        if (b3 > 3.0e-3 || b3 > u3 / 2.0) fail = 1;
        if (!fail) $display("TEST PASSED (viterbi K=7 r=1/2, 3/4 punctured)");
        else       $display("TEST FAILED");
        $finish;
    end
endmodule
