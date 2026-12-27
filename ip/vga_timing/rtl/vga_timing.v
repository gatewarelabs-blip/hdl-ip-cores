// -----------------------------------------------------------------------------
// vga_timing : sync and pixel-coordinate generator for VGA style displays.
// Defaults are 640x480 @ 60 Hz (25.175 MHz pixel rate; 25 MHz works on normal
// monitors). `en` is a pixel clock enable, so a 100 MHz system clock with one
// `en` pulse every 4 clocks needs no extra clock.
// All outputs are registered and refer to the same pixel.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module vga_timing #(
    parameter TARGET   = "FPGA",   // "FPGA" or "ASIC" (no difference in this core)
    parameter H_ACTIVE = 640, parameter H_FP = 16, parameter H_SYNC = 96, parameter H_BP = 48,
    parameter V_ACTIVE = 480, parameter V_FP = 10, parameter V_SYNC = 2,  parameter V_BP = 33,
    parameter HS_POL   = 0,        // level of hsync during the sync pulse
    parameter VS_POL   = 0,
    parameter CW       = 12        // coordinate width
) (
    input  wire          clk,
    input  wire          rst,        // synchronous, active high
    input  wire          en,         // one pulse per pixel
    output reg           hsync,
    output reg           vsync,
    output reg           de,         // high on visible pixels
    output reg  [CW-1:0] x,          // 0 .. H_ACTIVE-1 while de
    output reg  [CW-1:0] y,          // 0 .. V_ACTIVE-1 while de
    output reg           line_start, // first pixel of a visible line
    output reg           frame_start // first pixel of a frame
);
    localparam H_TOTAL = H_ACTIVE + H_FP + H_SYNC + H_BP;
    localparam V_TOTAL = V_ACTIVE + V_FP + V_SYNC + V_BP;
    localparam HS_BEG = H_ACTIVE + H_FP, HS_END = HS_BEG + H_SYNC;
    localparam VS_BEG = V_ACTIVE + V_FP, VS_END = VS_BEG + V_SYNC;
    localparam [0:0] HSP = HS_POL, VSP = VS_POL;

    reg [CW-1:0] hc, vc;
    wire h_last = (hc == H_TOTAL - 1);
    wire v_last = (vc == V_TOTAL - 1);
    wire vis    = (hc < H_ACTIVE) && (vc < V_ACTIVE);

    always @(posedge clk) begin
        if (rst) begin
            hc <= 0; vc <= 0; x <= 0; y <= 0; de <= 1'b0;
            hsync <= ~HSP; vsync <= ~VSP; line_start <= 1'b0; frame_start <= 1'b0;
        end else if (en) begin
            hc <= h_last ? {CW{1'b0}} : hc + 1'b1;
            if (h_last) vc <= v_last ? {CW{1'b0}} : vc + 1'b1;
            hsync       <= (hc >= HS_BEG && hc < HS_END) ? HSP : ~HSP;
            vsync       <= (vc >= VS_BEG && vc < VS_END) ? VSP : ~VSP;
            de          <= vis;
            x           <= hc;
            y           <= vc;
            line_start  <= vis && hc == 0;
            frame_start <= hc == 0 && vc == 0;
        end
    end
endmodule
