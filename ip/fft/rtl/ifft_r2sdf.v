// -----------------------------------------------------------------------------
// ifft_r2sdf (BASIC) : streaming inverse FFT, the counterpart of fft_r2sdf.
//
//  Same parameters, ports, ordering and scaling as fft_r2sdf; computes
//      X[k] = (1/N) * sum_n x[n] * exp(+j*2*pi*n*k/N)
//  (the 1/N of the 1/2-per-stage scaling is the usual IFFT normalisation).
//  Implemented with the swap identity IFFT(x) = swap(FFT(swap(x))), where swap
//  exchanges real and imaginary parts, so it reuses the FFT datapath exactly
//  (no extra logic, no extra latency). Input natural order, OUTPUT IN
//  BIT-REVERSED ORDER like the forward core. To get natural order out, feed it
//  bit-reversed data from a forward core's output (the classic FFT -> filter ->
//  IFFT chain works without any reordering memory if the IFFT input is natural
//  order: use a bit-reversal buffer in between, or a DIT/DIF pair).
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module ifft_r2sdf #(
    parameter TARGET = "FPGA",
    parameter LOG2N = 6,
    parameter W     = 16,
    parameter TW    = 16
) (
    input  wire                clk,
    input  wire                rst,
    input  wire                in_valid,
    input  wire signed [W-1:0] in_re,
    input  wire signed [W-1:0] in_im,
    output wire                out_valid,
    output wire                out_first,
    output wire signed [W-1:0] out_re,
    output wire signed [W-1:0] out_im
);
    wire signed [W-1:0] f_re, f_im;
    fft_r2sdf #(.TARGET(TARGET), .LOG2N(LOG2N), .W(W), .TW(TW)) u_fft (
        .clk(clk), .rst(rst), .in_valid(in_valid), .in_re(in_im), .in_im(in_re),
        .out_valid(out_valid), .out_first(out_first), .out_re(f_re), .out_im(f_im));
    assign out_re = f_im;
    assign out_im = f_re;
endmodule
