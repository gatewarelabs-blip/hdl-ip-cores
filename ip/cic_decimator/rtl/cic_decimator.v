// -----------------------------------------------------------------------------
// cic_decimator (BASIC) : N-stage CIC decimator, differential delay 1,
//                         compile-time decimation ratio R.
//
//  * N integrators at the input rate, decimation by R, N combs at the output
//    rate. No multipliers. Hogenauer register growth BW = W + N*ceil(log2 R).
//  * Output = the OUT_W most significant bits of the BW-bit result (truncation).
//    With R a power of two and OUT_W = W the DC gain is exactly 1; otherwise the
//    gain is R^N / 2^(BW-OUT_W).
//  * in_valid is a clock enable; one out_valid pulse per R valid inputs.
//
//  The ADVANCED version makes R and the output scaling run-time inputs, rounds
//  and saturates the output.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module cic_decimator #(
    parameter TARGET = "FPGA",
    parameter W     = 16,
    parameter N     = 4,
    parameter R     = 16,                // decimation ratio, >= 2
    parameter OUT_W = 16
) (
    input  wire                     clk,
    input  wire                     rst,
    input  wire                     in_valid,
    input  wire signed [W-1:0]      in_data,
    output wire                     out_valid,
    output wire signed [OUT_W-1:0]  out_data
);
    localparam BW = W + N * $clog2(R);
    localparam CW = $clog2(R + 1);

    reg signed [BW-1:0] integ [0:N-1];
    reg [CW-1:0]        cnt;
    reg signed [BW-1:0] samp;
    reg                 samp_v;
    integer k;

    always @(posedge clk) begin
        samp_v <= 1'b0;
        if (rst) begin
            for (k = 0; k < N; k = k + 1) integ[k] <= 0;
            cnt <= 0; samp <= 0;
        end else if (in_valid) begin
            integ[0] <= integ[0] + in_data;
            for (k = 1; k < N; k = k + 1) integ[k] <= integ[k] + integ[k-1];
            if (cnt == R - 1) begin
                cnt <= 0; samp <= integ[N-1]; samp_v <= 1'b1;
            end else cnt <= cnt + 1'b1;
        end
    end

    reg signed [BW-1:0] dly [0:N-1];
    reg signed [BW-1:0] cs  [0:N-1];
    reg [N-1:0]         cv;

    always @(posedge clk) begin
        if (rst) begin
            cv <= 0;
            for (k = 0; k < N; k = k + 1) begin dly[k] <= 0; cs[k] <= 0; end
        end else begin
            cv[0] <= samp_v;
            if (samp_v) begin cs[0] <= samp - dly[0]; dly[0] <= samp; end
            for (k = 1; k < N; k = k + 1) begin
                cv[k] <= cv[k-1];
                if (cv[k-1]) begin cs[k] <= cs[k-1] - dly[k]; dly[k] <= cs[k-1]; end
            end
        end
    end

    assign out_valid = cv[N-1];
    assign out_data  = cs[N-1][BW-1 -: OUT_W];          // top OUT_W bits (OUT_W <= BW)
endmodule
