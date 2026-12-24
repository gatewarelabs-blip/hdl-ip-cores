// -----------------------------------------------------------------------------
// conv_deinterleaver (BASIC) : inverse of `conv_interleaver` (same B and M).
//   Same ports as `conv_interleaver`; equivalent to DEINT = 1. An interleaver
//   followed by this block delays the stream by (B-1)*M*B symbols; align the
//   deinterleaver's in_first with branch 0 of the interleaved stream.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module conv_deinterleaver #(
    parameter TARGET = "FPGA",
    parameter DW = 8,
    parameter B  = 12,
    parameter M  = 17
) (
    input  wire                     clk,
    input  wire                     rst,
    input  wire                     in_valid,
    input  wire                     in_first,
    input  wire [DW-1:0]            in_data,
    output wire                     out_valid,
    output wire [DW-1:0]            out_data
);
    conv_interleaver #(.TARGET(TARGET), .DW(DW), .B(B), .M(M), .DEINT(1)) u (
        .clk(clk), .rst(rst), .in_valid(in_valid), .in_first(in_first),
        .in_data(in_data), .out_valid(out_valid), .out_data(out_data));
endmodule
