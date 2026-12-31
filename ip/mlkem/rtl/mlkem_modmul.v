// -----------------------------------------------------------------------------
// mlkem_modmul : x = a*b + c, then quo = x / 3329 and rem = x mod 3329.
//
//  * Valid for x < 3329*3329 (checked over the whole range by tb/mlkem_ref.py).
//  * Fully pipelined, result 6 clocks after the operands, no data-dependent timing.
//  * One 12x12 multiplier (a DSP slice on FPGAs); the reduction uses shifts and adds
//    (Barrett with 5039 = floor(2^24 / 3329)).
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module mlkem_modmul (
    input  wire        clk,
    input  wire [11:0] a,
    input  wire [11:0] b,
    input  wire [11:0] c,
    output reg  [11:0] rem,
    output reg  [12:0] quo,
    output reg  [23:0] raw        // a*b + c, same time as rem and quo
);
    reg [11:0] a1, b1, c1;
    reg [23:0] m, x3, x4, x5;
    reg [12:0] t4, t5, r5;

    wire [36:0] xw  = x3;
    wire [36:0] p   = (xw << 12) + (xw << 10) - ((xw << 6) + (xw << 4) + xw);      // x3 * 5039
    wire [12:0] tq  = (t4 << 11) + (t4 << 10) + (t4 << 8) + t4;                    // t4 * 3329 mod 2^13
    wire        big = (r5 >= 13'd3329);

    always @(posedge clk) begin
        a1 <= a; b1 <= b; c1 <= c;
        m  <= a1 * b1 + c1;
        x3 <= m;
        t4 <= p[36:24];                  x4 <= x3;
        r5 <= x4[12:0] - tq;             x5 <= x4;      t5 <= t4;
        rem <= big ? r5 - 13'd3329 : r5;
        quo <= t5 + big;
        raw <= x5;
    end
endmodule
