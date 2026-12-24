// -----------------------------------------------------------------------------
// fir_filter (BASIC) : N-tap FIR, transposed form, constant coefficients.
//
//  * Transposed (broadcast) structure: every tap is `multiplier + adder +
//    register` = one DSP48 slice, no long adder chain on the data input.
//  * Coefficients are a packed signed parameter, tap i at COEFFS[i*CW +: CW]
//    (tap 0 multiplies the newest sample). Constant coefficients let the tools
//    simplify multipliers (zeros, powers of two) automatically.
//  * Full-precision accumulation (W + CW + clog2 N bits), output scaled by
//    >>> SHIFT with round-half-up and saturation to OUT_W bits.
//  * in_valid is a clock enable; out_valid follows one clock later.
//
//  The ADVANCED version has run-time coefficient reload and output scaling.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module fir_filter #(
    parameter TARGET = "FPGA",
    parameter N      = 8,
    parameter W      = 16,
    parameter CW     = 16,
    parameter OUT_W  = 16,
    parameter SHIFT  = 15,                 // output = acc / 2^SHIFT
    parameter [N*CW-1:0] COEFFS = {N*CW{1'b0}}
) (
    input  wire                     clk,
    input  wire                     rst,
    input  wire                     in_valid,
    input  wire signed [W-1:0]      in_data,
    output reg                      out_valid,
    output wire signed [OUT_W-1:0]  out_data
);
    localparam AW = W + CW + $clog2(N);

    reg signed [AW-1:0] r [0:N-1];

    genvar i;
    generate
        for (i = 0; i < N; i = i + 1) begin : g_tap
            wire signed [CW-1:0] c    = COEFFS[i*CW +: CW];
            wire signed [W+CW-1:0] p  = in_data * c;
            if (i == N - 1) begin : g_last
                always @(posedge clk)
                    if (rst)           r[i] <= 0;
                    else if (in_valid) r[i] <= p;
            end else begin : g_mid
                always @(posedge clk)
                    if (rst)           r[i] <= 0;
                    else if (in_valid) r[i] <= r[i+1] + p;
            end
        end
    endgenerate

    always @(posedge clk) out_valid <= rst ? 1'b0 : in_valid;

    localparam signed [AW-1:0] RND  = (SHIFT == 0) ? 0 : ({{(AW-1){1'b0}}, 1'b1} << (SHIFT - 1));
    localparam signed [AW-1:0] MAXV = ({{(AW-1){1'b0}}, 1'b1} << (OUT_W - 1)) - 1;
    localparam signed [AW-1:0] MINV = -({{(AW-1){1'b0}}, 1'b1} << (OUT_W - 1));

    wire signed [AW-1:0] scaled = (r[0] + RND) >>> SHIFT;
    assign out_data = (scaled > MAXV) ? MAXV[OUT_W-1:0] :
                      (scaled < MINV) ? MINV[OUT_W-1:0] : scaled[OUT_W-1:0];
endmodule
