`timescale 1ns/1ps
// Streams 4 random frames through the FFT, compares frames 0..2 against a
// floating point DFT (scaled by 1/N, bit-reversed bin order).
module ifft_chk #(parameter LOG2N = 6, parameter W = 16, parameter TW = 16, parameter GAP = 0) (
    input wire clk, input wire rst, output reg done, output reg [31:0] errs, output real maxerr_o
);
    localparam N = 1 << LOG2N;
    localparam NF = 5;
    localparam real PI = 3.14159265358979;

    reg in_valid = 0;
    reg signed [W-1:0] in_re = 0, in_im = 0;
    wire out_valid, out_first;
    wire signed [W-1:0] out_re, out_im;

    ifft_r2sdf #(.LOG2N(LOG2N), .W(W), .TW(TW)) dut (
        .clk(clk), .rst(rst), .in_valid(in_valid), .in_re(in_re), .in_im(in_im),
        .out_valid(out_valid), .out_first(out_first), .out_re(out_re), .out_im(out_im));

    integer xr [0:NF*N-1];
    integer xi [0:NF*N-1];
    integer n_in = 0, n_out = 0, i, f, m, k, n;
    real ar, ai, ang, er, ei, d, maxerr;

    function integer bitrev(input integer v);
        integer b;
        begin
            bitrev = 0;
            for (b = 0; b < LOG2N; b = b + 1) bitrev = bitrev | (((v >> b) & 1) << (LOG2N - 1 - b));
        end
    endfunction

    initial begin
        done = 0; errs = 0; maxerr = 0.0; maxerr_o = 0.0;
        for (i = 0; i < NF*N; i = i + 1) begin
            xr[i] = ($random % 24000);
            xi[i] = ($random % 24000);
        end
        for (i = 0; i < N; i = i + 1) begin           // frame 1: a pure tone
            xr[N + i] = $rtoi(20000.0 * $cos(2.0 * PI * 5 * i / N));
            xi[N + i] = $rtoi(20000.0 * $sin(2.0 * PI * 5 * i / N));
        end
        wait (!rst);
    end

    always @(negedge clk) if (!rst) begin
        if (n_in < NF*N && (GAP == 0 || ($random & 3) != 0)) begin
            in_valid = 1; in_re = xr[n_in]; in_im = xi[n_in]; n_in = n_in + 1;
        end else in_valid = 0;
    end

    always @(posedge clk) if (out_valid) begin
        f = n_out / N; m = n_out % N;
        if (f < NF - 2) begin
            k = bitrev(m);
            if (m == 0 && !out_first) begin errs = errs + 1; $display("out_first misplaced"); end
            ar = 0.0; ai = 0.0;
            for (n = 0; n < N; n = n + 1) begin
                ang = 2.0 * PI * k * n / N;
                ar = ar + xr[f*N + n] * $cos(ang) - xi[f*N + n] * $sin(ang);
                ai = ai + xr[f*N + n] * $sin(ang) + xi[f*N + n] * $cos(ang);
            end
            er = ar / N - out_re; ei = ai / N - out_im;
            if (er < 0) er = -er;
            if (ei < 0) ei = -ei;
            if (er > maxerr) maxerr = er;
            if (ei > maxerr) maxerr = ei;
            if (er > 4.0 || ei > 4.0) begin
                errs = errs + 1;
                if (errs < 6) $display("[N=%0d] frame %0d bin %0d got (%0d,%0d) exp (%0f,%0f)", N, f, k, out_re, out_im, ar/N, ai/N);
            end
        end
        n_out = n_out + 1;
    end

    initial begin
        wait (n_out >= (NF-2)*N);
        repeat (3) @(posedge clk);
        maxerr_o = maxerr;
        done = 1;
    end
endmodule

module tb_ifft;
    reg clk = 0, rst = 1;
    always #5 clk = ~clk;
    wire [3:0] d; wire [31:0] e0, e1, e2, e3;
    real m0, m1, m2, m3;

    ifft_chk #(.LOG2N(1), .W(16), .TW(16))             c0 (clk, rst, d[0], e0, m0);
    ifft_chk #(.LOG2N(4), .W(16), .TW(16))             c1 (clk, rst, d[1], e1, m1);
    ifft_chk #(.LOG2N(6), .W(16), .TW(16), .GAP(1))    c2 (clk, rst, d[2], e2, m2);
    ifft_chk #(.LOG2N(10), .W(18), .TW(18))            c3 (clk, rst, d[3], e3, m3);

    initial begin
        repeat (5) @(posedge clk); rst = 0;
        wait (&d);
        $display("max abs error (LSB): N=2: %0f  N=16: %0f  N=64(gaps): %0f  N=1024(W=18): %0f", m0, m1, m2, m3);
        if ((e0|e1|e2|e3) == 0) $display("TEST PASSED (ifft_r2sdf N=2,16,64,1024)");
        else $display("TEST FAILED (errs %0d %0d %0d %0d)", e0, e1, e2, e3);
        $finish;
    end
    initial begin #200000000; $display("TIMEOUT"); $finish; end
endmodule
