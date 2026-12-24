// -----------------------------------------------------------------------------
// descrambler (BASIC) : the receive-side counterpart of `scrambler`.
//   MULTIPLICATIVE = 1 : self-synchronising descrambler (scrambler MODE 1 on the
//                        transmit side); recovers after LMAX bits, no sync needed.
//   MULTIPLICATIVE = 0 : additive descrambler (scrambler MODE 0); same TAPS and
//                        SEED as the transmitter, `sync` with the first word.
//  Ports and other parameters are identical to `scrambler`.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module descrambler #(
    parameter TARGET = "FPGA",
    parameter DW        = 8,
    parameter LMAX      = 7,
    parameter [LMAX-1:0] TAPS = 7'h48,
    parameter [LMAX-1:0] SEED = 7'h7F,
    parameter MULTIPLICATIVE = 1,
    parameter MSB_FIRST = 0
) (
    input  wire            clk,
    input  wire            rst,
    input  wire            sync,
    input  wire            in_valid,
    input  wire [DW-1:0]   in_data,
    output wire            out_valid,
    output wire [DW-1:0]   out_data
);
    scrambler #(.TARGET(TARGET), .DW(DW), .LMAX(LMAX), .TAPS(TAPS), .SEED(SEED),
                .MODE(MULTIPLICATIVE ? 2 : 0), .MSB_FIRST(MSB_FIRST)) u (
        .clk(clk), .rst(rst), .sync(sync), .in_valid(in_valid), .in_data(in_data),
        .out_valid(out_valid), .out_data(out_data));
endmodule
