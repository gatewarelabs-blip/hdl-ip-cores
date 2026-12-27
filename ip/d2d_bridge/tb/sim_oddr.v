// Simulation model of the AMD ODDRE1 primitive (testbench only).
`timescale 1ns/1ps
module ODDRE1 (output reg Q, input wire C, input wire D1, input wire D2, input wire SR);
    reg d2r = 0;
    initial Q = 0;
    always @(posedge C) begin Q <= SR ? 1'b0 : D1; d2r <= D2; end
    always @(negedge C) Q <= SR ? 1'b0 : d2r;
endmodule
