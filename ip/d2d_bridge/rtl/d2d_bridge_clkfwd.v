// Forwarded link clock: rises in the middle of each data word.
// TARGET "FPGA" uses the AMD UltraScale/UltraScale+ ODDRE1 output register.
// TARGET "ASIC" inverts the clock; replace with the library's clock output cell.
`timescale 1ns/1ps
module d2d_bridge_clkfwd #(
    parameter TARGET = "FPGA"
) (
    input  wire clk,
    output wire clk_out
);
    generate
        if (TARGET == "FPGA") begin : g_fpga
            ODDRE1 u_oddr (.Q(clk_out), .C(clk), .D1(1'b0), .D2(1'b1), .SR(1'b0));
        end else begin : g_asic
            assign clk_out = ~clk;
        end
    endgenerate
endmodule
