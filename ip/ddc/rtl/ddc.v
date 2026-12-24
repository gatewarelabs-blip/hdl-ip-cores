// -----------------------------------------------------------------------------
// ddc : Digital Down-Converter (RF/IF sampling front-end building block).
//
//   real ADC samples -> x [cos(wL n) , -sin(wL n)] -> CIC low-pass + decimate
//                                                    -> complex baseband I/Q
//
//  * Quadrature NCO (CORDIC based, tuned by `ftw`, 32-bit => sub-Hz steps).
//  * Mixer: two W x W signed multipliers (2 DSP slices), scaled back to W bits.
//  * Two CIC decimators (N stages, ratio R, OUT_W = W). With R a power of two
//    the CIC DC gain is exactly 1, so a full-scale tone at the LO frequency
//    yields I = A/2, Q = 0. (BASIC version: R and the LO phase are fixed; the
//    ADVANCED version makes ratio, scaling and LO phase run-time inputs.)
//  * Follow with fir_filter (CIC droop / channel compensation) at the low rate.
//  * in_valid is the ADC sample strobe (may be gated); out_valid is one pulse
//    per R input strobes.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module ddc #(
    parameter TARGET = "FPGA",
    parameter W      = 16,
    parameter PHW    = 32,
    parameter ITER   = 16,
    parameter CIC_N  = 4,
    parameter CIC_R  = 16                 // decimation ratio (power of two -> unity gain)
) (
    input  wire                 clk,
    input  wire                 rst,
    input  wire [PHW-1:0]       ftw,           // LO frequency word (changeable any time)
    input  wire                 in_valid,
    input  wire signed [W-1:0]  in_data,
    output wire                 out_valid,
    output wire signed [W-1:0]  out_i,
    output wire signed [W-1:0]  out_q
);
    localparam LAT = ITER + 2;                 // nco_dds latency (en -> out_valid)

    wire                lo_valid;
    wire signed [W-1:0] lo_cos, lo_sin;

    nco_dds #(.TARGET(TARGET), .PHW(PHW), .W(W), .PW(18), .ITER(ITER)) u_nco (
        .clk(clk), .rst(rst), .en(in_valid), .ftw(ftw), .poff({PHW{1'b0}}),
        .out_valid(lo_valid), .cos_o(lo_cos), .sin_o(lo_sin));

    // align the ADC data with the LO
    reg signed [W-1:0] dly [0:LAT-1];
    integer k;
    always @(posedge clk) begin
        dly[0] <= in_data;
        for (k = 1; k < LAT; k = k + 1) dly[k] <= dly[k-1];
    end
    wire signed [W-1:0] x_al = dly[LAT-1];

    // mixer (registered)
    reg signed [W-1:0] mi, mq;
    reg                mv;
    wire signed [2*W-1:0] pi_ = x_al * lo_cos;
    wire signed [2*W-1:0] pq_ = -(x_al * lo_sin);
    always @(posedge clk) begin
        mv <= rst ? 1'b0 : lo_valid;
        mi <= (pi_ + (1 <<< (W - 2))) >>> (W - 1);
        mq <= (pq_ + (1 <<< (W - 2))) >>> (W - 1);
    end

    wire vi, vq;
    cic_decimator #(.TARGET(TARGET), .W(W), .N(CIC_N), .R(CIC_R), .OUT_W(W)) u_cic_i (
        .clk(clk), .rst(rst), .in_valid(mv), .in_data(mi), .out_valid(vi), .out_data(out_i));
    cic_decimator #(.TARGET(TARGET), .W(W), .N(CIC_N), .R(CIC_R), .OUT_W(W)) u_cic_q (
        .clk(clk), .rst(rst), .in_valid(mv), .in_data(mq), .out_valid(vq), .out_data(out_q));

    assign out_valid = vi;
endmodule
