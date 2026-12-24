// -----------------------------------------------------------------------------
// crc_gen (BASIC) : parameterised parallel CRC engine, compile-time polynomial.
//
//  * Processes DW bits per clock (DW multiple of 8, byte 0 = data[7:0]).
//  * WIDTH / POLY / INIT / REFLECT / XOROUT are parameters; the bit-serial
//    function below is unrolled at elaboration into a pure XOR tree.
//  * POLY is in normal (MSB-first) form, INIT in the internal state domain.
//  * REFLECT=1 : LSB-first input and reflected output (CRC-32/Ethernet, ARC).
//    REFLECT=0 : MSB-first, no reflection (CRC-16/CCITT-FALSE, CRC-8).
//  * `init` reloads INIT (start of frame); `valid` consumes `data`;
//    `crc` = state ^ XOROUT, valid the cycle after the last word.
//
//  The ADVANCED version makes width, polynomial, init, xor-out and reflection
//  run-time inputs (one build serves many CRCs).
//
//  Check values for "123456789":
//    CRC-32      W=32 POLY=04C11DB7 INIT=FFFFFFFF REFLECT=1 XOROUT=FFFFFFFF -> CBF43926
//    CRC-16/ARC  W=16 POLY=8005 INIT=0000 REFLECT=1 XOROUT=0000              -> BB3D
//    CRC-16/CCITT-FALSE W=16 POLY=1021 INIT=FFFF REFLECT=0 XOROUT=0000       -> 29B1
//    CRC-8       W=8  POLY=07 INIT=00 REFLECT=0 XOROUT=00                    -> F4
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module crc_gen #(
    parameter TARGET = "FPGA",
    parameter WIDTH   = 32,
    parameter DW      = 8,
    parameter [WIDTH-1:0] POLY   = 32'h04C11DB7,
    parameter [WIDTH-1:0] INIT   = 32'hFFFFFFFF,
    parameter             REFLECT = 1,
    parameter [WIDTH-1:0] XOROUT = 32'hFFFFFFFF
) (
    input  wire             clk,
    input  wire             rst,        // synchronous, active high
    input  wire             init,       // reload INIT (has priority over valid)
    input  wire             valid,
    input  wire [DW-1:0]    data,
    output wire [WIDTH-1:0] crc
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

    always @(posedge clk) begin
        if (rst || init) state <= INIT;
        else if (valid)  state <= step(state, data);
    end

    assign crc = state ^ XOROUT;
endmodule
