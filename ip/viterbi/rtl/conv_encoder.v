// -----------------------------------------------------------------------------
// conv_encoder (BASIC) : rate-1/2 convolutional encoder, constraint length K.
//
//  Defaults are the CCSDS / DVB / 802.11 / GSM-EDGE-class "NASA" code
//  K = 7, G0 = 171 (octal), G1 = 133 (octal).
//  Generator bit K-1 taps the newest input bit. The shift register starts in
//  state 0; to terminate a block feed K-1 zero bits.
//  OUT_INV[i] inverts coded output i (CCSDS inverts the second one: 2'b10).
//  One input bit per clock enable, output registered (1 clock latency).
//
//  The ADVANCED version takes generators, inversion and constraint length as
//  run-time inputs.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module conv_encoder #(
    parameter TARGET = "FPGA",
    parameter K       = 7,
    parameter G0      = 121,                 // 8'o171
    parameter G1      = 91,                  // 8'o133
    parameter OUT_INV = 0
) (
    input  wire clk,
    input  wire rst,
    input  wire in_valid,
    input  wire in_bit,
    output reg  out_valid,
    output reg  c0,
    output reg  c1
);
    localparam [K-1:0] P0 = G0;
    localparam [K-1:0] P1 = G1;

    reg  [K-2:0] state;
    wire [K-1:0] reg_w = {in_bit, state};

    always @(posedge clk) begin
        out_valid <= 1'b0;
        if (rst) begin
            state <= 0; c0 <= 1'b0; c1 <= 1'b0;
        end else if (in_valid) begin
            state     <= reg_w[K-1:1];
            c0        <= ^(reg_w & P0) ^ OUT_INV[0];
            c1        <= ^(reg_w & P1) ^ OUT_INV[1];
            out_valid <= 1'b1;
        end
    end
endmodule
