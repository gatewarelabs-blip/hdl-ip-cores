// -----------------------------------------------------------------------------
// deinterleaver (BASIC) : exact inverse of `interleaver` (same ROWS x COLS).
//   Same ports as `interleaver`; equivalent to interleaver with DEINT = 1.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module deinterleaver #(
    parameter TARGET = "FPGA",
    parameter DW   = 8,
    parameter ROWS = 8,
    parameter COLS = 16
) (
    input  wire                     clk,
    input  wire                     rst,
    output wire                     idle,
    input  wire                     in_valid,
    input  wire [DW-1:0]            in_data,
    output wire                     in_ready,
    output wire                     out_valid,
    output wire [DW-1:0]            out_data,
    output wire                     out_first,
    output wire                     out_last
);
    interleaver #(.TARGET(TARGET), .DW(DW), .ROWS(ROWS), .COLS(COLS), .DEINT(1)) u (
        .clk(clk), .rst(rst), .idle(idle), .in_valid(in_valid), .in_data(in_data),
        .in_ready(in_ready), .out_valid(out_valid), .out_data(out_data),
        .out_first(out_first), .out_last(out_last));
endmodule
