// -----------------------------------------------------------------------------
// cic_interpolator (BASIC) : N-stage CIC interpolator, differential delay 1,
//                            compile-time interpolation ratio R. Counterpart of
//                            cic_decimator (used in the transmit chain, see duc).
//
//  * N combs at the LOW rate, zero-stuffing by R, N integrators at the HIGH
//    rate. No multipliers. Every stage is registered (one add/subtract per
//    clock), so the core runs at the full fabric clock.
//  * Timing interface (pull style, no handshake FIFO needed):
//      en       high-rate sample strobe: one output sample per en pulse
//      in_req   high when the NEXT en pulse will consume in_data; present the
//               next low-rate sample (and keep it stable) while in_req is high.
//               in_req is high once per R en pulses.
//      out_valid one clock after every en pulse
//  * Gain: the register width is BW = W + (N-1)*ceil(log2 R) and the output is
//    its top OUT_W bits, so for R a power of two and OUT_W = W the DC gain is
//    exactly 1 (R^(N-1) / 2^((N-1)*log2 R)). For other R the gain is
//    R^(N-1) / 2^((N-1)*ceil(log2 R)) < 1.
//  * Latency: N low-rate samples in the combs plus N+1 clocks at the high rate.
//
//  The ADVANCED version makes R and the output scaling run-time inputs and
//  rounds / saturates the output.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module cic_interpolator #(
    parameter TARGET = "FPGA",
    parameter W     = 16,
    parameter N     = 4,
    parameter R     = 16,                // interpolation ratio, >= 2
    parameter OUT_W = 16
) (
    input  wire                     clk,
    input  wire                     rst,
    input  wire                     en,          // high-rate sample strobe
    output wire                     in_req,      // next en consumes in_data
    input  wire signed [W-1:0]      in_data,
    output reg                      out_valid,
    output wire signed [OUT_W-1:0]  out_data
);
    localparam L  = (R > 1) ? $clog2(R) : 1;
    localparam BW = W + (N - 1) * L;
    localparam CW = $clog2(R + 1);

    reg [CW-1:0] cnt;
    assign in_req = (cnt == 0);
    wire take = en && in_req;

    // ---- comb section at the low rate (registered stage by stage) ----
    reg signed [BW-1:0] dly [0:N-1];
    reg signed [BW-1:0] cs  [0:N-1];
    integer k;
    always @(posedge clk) begin
        if (rst) begin
            for (k = 0; k < N; k = k + 1) begin dly[k] <= 0; cs[k] <= 0; end
        end else if (take) begin
            cs[0]  <= in_data - dly[0];
            dly[0] <= in_data;
            for (k = 1; k < N; k = k + 1) begin
                cs[k]  <= cs[k-1] - dly[k];
                dly[k] <= cs[k-1];
            end
        end
    end

    // ---- zero stuffing + integrators at the high rate ----
    reg signed [BW-1:0] integ [0:N-1];
    wire signed [BW-1:0] stuffed = in_req ? cs[N-1] : {BW{1'b0}};
    always @(posedge clk) begin
        out_valid <= en & ~rst;
        if (rst) begin
            cnt <= 0;
            for (k = 0; k < N; k = k + 1) integ[k] <= 0;
        end else if (en) begin
            cnt <= (cnt == R - 1) ? {CW{1'b0}} : cnt + 1'b1;
            integ[0] <= integ[0] + stuffed;
            for (k = 1; k < N; k = k + 1) integ[k] <= integ[k] + integ[k-1];
        end
    end

    assign out_data = integ[N-1][BW-1 -: OUT_W];
endmodule
