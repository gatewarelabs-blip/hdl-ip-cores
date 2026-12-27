// -----------------------------------------------------------------------------
// vga_signature : CRC-32 of every visible frame, to check a picture without a
// monitor (in simulation and on the board). Each visible pixel adds two bytes,
// the 16-bit value 0x0RGB low byte first, so the result equals Python's
//     zlib.crc32(b"".join(p.to_bytes(2, "little") for p in pixels))
// The signature of a frame is delivered when its vsync pulse begins. The first
// signature after reset may cover a partial frame.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module vga_signature #(
    parameter TARGET = "FPGA",     // "FPGA" or "ASIC" (no difference in this core)
    parameter VS_POL = 0           // level of vsync during the sync pulse
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        en,         // pixel clock enable
    input  wire        de,         // visible pixel, aligned with rgb and vsync
    input  wire        vsync,
    input  wire [11:0] rgb,
    output reg  [31:0] signature,
    output reg         valid,      // one clock pulse with a new signature
    output reg  [15:0] frames      // number of signatures so far
);
    localparam [0:0] VSP = VS_POL;
    reg [31:0] crc;
    reg        vs_d;

    wire [15:0] px = {4'h0, rgb};
    reg  [31:0] nx;
    integer i;
    always @* begin
        nx = crc;
        for (i = 0; i < 16; i = i + 1)
            nx = (nx >> 1) ^ ((nx[0] ^ px[i]) ? 32'hEDB88320 : 32'd0);
    end

    always @(posedge clk) begin
        if (rst) begin
            crc <= 32'hFFFF_FFFF; vs_d <= ~VSP; signature <= 32'd0; valid <= 1'b0; frames <= 16'd0;
        end else begin
            valid <= 1'b0;
            if (en) begin
                vs_d <= vsync;
                if (vsync == VSP && vs_d != VSP) begin
                    signature <= ~crc; valid <= 1'b1; frames <= frames + 1'b1;
                    crc <= 32'hFFFF_FFFF;
                end else if (de)
                    crc <= nx;
            end
        end
    end
endmodule
