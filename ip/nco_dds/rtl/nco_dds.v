// -----------------------------------------------------------------------------
// nco_dds : numerically controlled oscillator / DDS, quadrature output.
//
//  * PHW-bit phase accumulator -> f_out = ftw / 2^PHW * f_clk (tuning step
//    f_clk / 2^PHW, e.g. 0.023 Hz at 100 MHz with PHW = 32).
//  * Sine/cosine from a pipelined CORDIC: no ROM, no multipliers; spur level is
//    set by PW (phase bits fed to the CORDIC), W and ITER (not characterised
//    here - measure with an FFT of the output).
//  * `poff` : phase offset word (same scaling as ftw) for phase modulation / sync.
//  * `en`   : accumulator advances (and out_valid pulses) only when high.
//  * Amplitude is ~0.9996 of full scale (never wraps).
//  * Latency: 2 + ITER clocks from ftw to output.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module nco_dds #(
    parameter TARGET = "FPGA",
    parameter PHW  = 32,
    parameter W    = 16,
    parameter PW   = 18,                 // phase bits into the CORDIC (<= PHW)
    parameter ITER = 16
) (
    input  wire                 clk,
    input  wire                 rst,
    input  wire                 en,
    input  wire [PHW-1:0]       ftw,
    input  wire [PHW-1:0]       poff,
    output wire                 out_valid,
    output wire signed [W-1:0]  cos_o,
    output wire signed [W-1:0]  sin_o
);
    // x0 = 0.6070 * (2^(W-1) - 1) : compensates the CORDIC gain 1.6468 and
    // leaves ~0.04 % headroom against internal rounding.
    localparam [63:0] X0_64 = (((64'd1 << (W - 1)) - 64'd1) * 64'd607000) / 64'd1000000;
    localparam signed [W-1:0] X0 = X0_64[W-1:0];

    reg  [PHW-1:0] acc;
    reg  [PHW-1:0] ph_r;
    reg            v_r;

    always @(posedge clk) begin
        if (rst) begin
            acc <= 0; ph_r <= 0; v_r <= 1'b0;
        end else begin
            v_r <= en;
            if (en) begin
                acc  <= acc + ftw;
                ph_r <= acc + poff;
            end
        end
    end

    cordic_rot #(.TARGET(TARGET), .W(W), .PW(PW), .ITER(ITER)) u_cordic (
        .clk(clk), .rst(rst),
        .in_valid(v_r), .x_in(X0), .y_in({W{1'b0}}),
        .phase(ph_r[PHW-1 -: PW]),
        .out_valid(out_valid), .x_out(cos_o), .y_out(sin_o));
endmodule
