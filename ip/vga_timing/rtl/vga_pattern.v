// -----------------------------------------------------------------------------
// vga_pattern : test picture for vga_timing - eight colour bars with a white
// one-pixel border, 4 bits per colour (Basys 3 / PMOD VGA style). The syncs are
// delayed with the colour, so connect the outputs of this module to the pins.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module vga_pattern #(
    parameter TARGET   = "FPGA",   // "FPGA" or "ASIC" (no difference in this core)
    parameter H_ACTIVE = 640,
    parameter V_ACTIVE = 480,
    parameter CW       = 12
) (
    input  wire          clk,
    input  wire          en,
    input  wire          hsync_i,
    input  wire          vsync_i,
    input  wire          de,
    input  wire [CW-1:0] x,
    input  wire [CW-1:0] y,
    output reg           hsync_o,
    output reg           vsync_o,
    output reg           de_o,
    output reg  [3:0]    r,
    output reg  [3:0]    g,
    output reg  [3:0]    b
);
    localparam BAR = H_ACTIVE / 8;
    reg [2:0] bar;
    integer i;
    always @* begin
        bar = 3'd0;
        for (i = 1; i < 8; i = i + 1)
            if (x >= i * BAR) bar = i;
    end
    wire border = (x == 0) || (x == H_ACTIVE - 1) || (y == 0) || (y == V_ACTIVE - 1);

    always @(posedge clk) if (en) begin
        hsync_o <= hsync_i;
        vsync_o <= vsync_i;
        de_o    <= de;
        r <= !de ? 4'h0 : (border || !bar[1]) ? 4'hF : 4'h0;
        g <= !de ? 4'h0 : (border || !bar[2]) ? 4'hF : 4'h0;
        b <= !de ? 4'h0 : (border || !bar[0]) ? 4'hF : 4'h0;
    end
endmodule
