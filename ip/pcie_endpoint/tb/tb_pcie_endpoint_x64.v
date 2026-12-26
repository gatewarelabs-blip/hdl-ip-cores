`timescale 1ns/1ps
// The same tests through the 64-bit stream wrapper.
module tb_pcie_endpoint_x64;
    tb_pcie_endpoint #(.X64(1)) u ();
endmodule
