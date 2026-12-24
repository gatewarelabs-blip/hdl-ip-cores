// -----------------------------------------------------------------------------
// fft_r2sdf (BASIC) : streaming radix-2 FFT, N = 2**LOG2N points (2 .. 1024),
//                     one complex sample per clock in, one out.
//
//  * Single-path delay feedback: only N-1 complex words of memory, LOG2N-1
//    complex multipliers (the last stage needs none), no control ROM.
//  * Input natural order, OUTPUT IN BIT-REVERSED ORDER (index m of a frame is
//    bin bitrev(m)). Feed frames back-to-back; latency is N-1 samples + LOG2N clocks.
//  * Output is scaled by 1/N (1/2 per stage), so full-scale input never
//    overflows. Output width = input width = W.
//  * in_valid is a clock enable (gaps allowed). out_valid marks real output
//    samples (start-up garbage is suppressed); out_first marks bin 0 of a frame.
//  * Twiddle width TW <= 18; fft_twiddle_rom serves every size up to 1024.
//
//  The ADVANCED version selects the size (2..1024) and the transform direction
//  (forward / inverse) at run time.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module fft_r2sdf #(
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
    localparam N = 1 << LOG2N;

    wire               v  [0:LOG2N];
    wire signed [W-1:0] re [0:LOG2N];
    wire signed [W-1:0] im [0:LOG2N];

    assign v[0] = in_valid;
    assign re[0] = in_re;
    assign im[0] = in_im;

    genvar s;
    generate
        for (s = 0; s < LOG2N; s = s + 1) begin : g_stage
            fft_r2sdf_stage #(.TARGET(TARGET), .W(W), .TW(TW), .D_LOG2(LOG2N - 1 - s)) u (
                .clk(clk), .rst(rst),
                .v_in(v[s]),   .xr_in(re[s]),   .xi_in(im[s]),
                .v_out(v[s+1]), .xr_out(re[s+1]), .xi_out(im[s+1]));
        end
    endgenerate

    // suppress the first N-1 output samples (pipeline fill)
    reg [LOG2N:0]   warm;
    reg [LOG2N-1:0] fcnt;
    wire ready = (warm == N - 1);

    always @(posedge clk) begin
        if (rst) begin
            warm <= 0; fcnt <= 0;
        end else if (v[LOG2N]) begin
            if (!ready) warm <= warm + 1'b1;
            else        fcnt <= fcnt + 1'b1;
        end
    end

    assign out_valid = v[LOG2N] & ready;
    assign out_first = out_valid & (fcnt == 0);
    assign out_re    = re[LOG2N];
    assign out_im    = im[LOG2N];
endmodule
