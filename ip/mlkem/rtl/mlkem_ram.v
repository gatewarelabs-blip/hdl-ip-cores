// -----------------------------------------------------------------------------
// mlkem_ram : RAM with one write port and one read port, registered read.
//             FPGA: infers block RAM.  ASIC: replace with a two-port SRAM macro
//             of the same behaviour (read data one clock after the address).
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module mlkem_ram #(
    parameter AW = 10,
    parameter DW = 12
) (
    input  wire          clk,
    input  wire          we,
    input  wire [AW-1:0] waddr,
    input  wire [DW-1:0] wdata,
    input  wire [AW-1:0] raddr,
    output reg  [DW-1:0] rdata
);
    reg [DW-1:0] mem [0:(1<<AW)-1];
    always @(posedge clk) begin
        if (we) mem[waddr] <= wdata;
        rdata <= mem[raddr];
    end
endmodule
