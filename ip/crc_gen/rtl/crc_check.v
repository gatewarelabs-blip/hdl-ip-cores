// -----------------------------------------------------------------------------
// crc_check (BASIC) : CRC frame checker, the receive-side counterpart of crc_gen.
//
//  Same parameters as crc_gen. The payload words are streamed with `valid`; the
//  final payload word carries `last = 1` and, at the same time, `rx_crc` holds
//  the CRC field received with the frame (assembled in the same bit order as
//  the `crc` output of crc_gen: e.g. for CRC-32/Ethernet the four FCS bytes in
//  transmission order, first byte = bits 7:0).
//
//  One clock after the last word: `done` pulses, `ok` = (calculated == rx_crc)
//  and `crc_calc` holds the calculated value. The next frame starts
//  automatically from INIT (no `init` needed between frames); `init` aborts a
//  partial frame. Frames may follow each other back to back and `valid` may
//  have gaps.
//
//  Note: a design that streams the CRC bytes through crc_gen instead and tests
//  for the constant residue works too; this block removes the need to know the
//  residue and to split the frame in the datapath.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module crc_check #(
    parameter TARGET = "FPGA",
    parameter WIDTH   = 32,
    parameter DW      = 8,
    parameter [WIDTH-1:0] POLY   = 32'h04C11DB7,
    parameter [WIDTH-1:0] INIT   = 32'hFFFFFFFF,
    parameter             REFLECT = 1,
    parameter [WIDTH-1:0] XOROUT = 32'hFFFFFFFF
) (
    input  wire             clk,
    input  wire             rst,
    input  wire             init,       // abort frame, next word starts a new one
    input  wire             valid,
    input  wire             last,       // with valid: final payload word of the frame
    input  wire [DW-1:0]    data,
    input  wire [WIDTH-1:0] rx_crc,     // received CRC, sampled with `last`

    output reg              done,
    output reg              ok,
    output reg  [WIDTH-1:0] crc_calc
);
    function [WIDTH-1:0] rev;
        input [WIDTH-1:0] x;
        integer k;
        begin
            for (k = 0; k < WIDTH; k = k + 1) rev[k] = x[WIDTH-1-k];
        end
    endfunction

    localparam [WIDTH-1:0] RPOLY = rev(POLY);

    function [WIDTH-1:0] step;
        input [WIDTH-1:0] c;
        input [DW-1:0]    d;
        integer i;
        reg [WIDTH-1:0] s;
        reg             b;
        begin
            s = c;
            for (i = 0; i < DW; i = i + 1) begin
                if (REFLECT) begin
                    b = d[i];
                    s = (s >> 1) ^ ((s[0] ^ b) ? RPOLY : {WIDTH{1'b0}});
                end else begin
                    b = d[(i/8)*8 + 7 - (i%8)];
                    s = (s << 1) ^ ((s[WIDTH-1] ^ b) ? POLY : {WIDTH{1'b0}});
                end
            end
            step = s;
        end
    endfunction

    reg [WIDTH-1:0] state;
    reg             fresh;                       // next word is the first of a frame
    wire [WIDTH-1:0] nxt = step(fresh ? INIT : state, data);

    always @(posedge clk) begin
        done <= 1'b0;
        if (rst || init) begin
            fresh <= 1'b1; state <= INIT;
            if (rst) begin ok <= 1'b0; crc_calc <= 0; end
        end else if (valid) begin
            state <= nxt;
            fresh <= last;
            if (last) begin
                done     <= 1'b1;
                crc_calc <= nxt ^ XOROUT;
                ok       <= ((nxt ^ XOROUT) == rx_crc);
            end
        end
    end
endmodule
