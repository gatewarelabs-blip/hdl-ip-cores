// -----------------------------------------------------------------------------
// noc_fabric_fifo : show-ahead FIFO used on every router input VC.
// The oldest flit sits in a register (`front`), so arbitration starts at a flip-flop;
// the rest are in a small RAM. Derived from the FIFO of the noc_router core.
//
// TARGET = "FPGA": the RAM write enable is just `push` (short path into LUTRAM).
// TARGET = "ASIC": a flit that bypasses the RAM is not written to it (fewer flip-flop
//                  array toggles). Both behave identically at the ports.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module noc_fabric_fifo #(
    parameter TARGET = "FPGA",
    parameter FW = 34,
    parameter DEPTH = 4
) (
    input  wire          clk,
    input  wire          rst,
    input  wire          push,
    input  wire [FW-1:0] din,
    input  wire          pop,
    output wire [FW-1:0] front,
    output wire          empty,
    output reg           overflow
);
    localparam PW = (DEPTH > 1) ? $clog2(DEPTH) : 1;
    reg [FW-1:0] mem [0:DEPTH-1];
    reg [PW-1:0] wp, rp;
    reg [PW:0]   mcnt;                 // flits in the RAM (not counting fr)
    reg [FW-1:0] fr;
    reg          fv;                   // fr holds a flit
    wire [PW+1:0] total = mcnt + fv;
    wire mem_nonempty = (mcnt != 0);
    wire refill = pop | ~fv;           // fr is being consumed, or is empty
    assign empty = ~fv;
    assign front = fr;

    wire we = (TARGET == "ASIC") ? (push & ~(refill & ~mem_nonempty)) : push;
    always @(posedge clk) if (we) mem[wp] <= din;

    always @(posedge clk) begin
        if (rst) begin wp <= 0; rp <= 0; mcnt <= 0; fv <= 1'b0; overflow <= 1'b0; end
        else begin
            if (push && total == DEPTH && !pop) overflow <= 1'b1;
            if (refill) begin
                if (mem_nonempty) begin
                    fr <= mem[rp]; fv <= 1'b1;
                    rp <= (rp == DEPTH - 1) ? {PW{1'b0}} : rp + 1'b1;
                    if (push) wp <= (wp == DEPTH - 1) ? {PW{1'b0}} : wp + 1'b1;
                    else mcnt <= mcnt - 1'b1;
                end else if (push) begin
                    fr <= din; fv <= 1'b1;
                end else begin
                    fv <= 1'b0;
                end
            end else if (push) begin
                wp <= (wp == DEPTH - 1) ? {PW{1'b0}} : wp + 1'b1;
                mcnt <= mcnt + 1'b1;
            end
        end
    end
endmodule
