// -----------------------------------------------------------------------------
// scrambler (BASIC) : additive or multiplicative scrambler / descrambler /
//                     PRBS generator with a compile-time polynomial, DW bits
//                     per clock.
//
//  LFSR model (Fibonacci). u[n] is the LFSR bit stream:
//        u[n] = XOR over k in TAPS of u[n-1-k]
//  The state register s holds s[k] = u[n-1-k] (s[0] = newest bit).
//  A polynomial x^d + ... + 1 with a term x^(d-j) means u[n] depends on u[n-j],
//  i.e. tap bit k = j-1. Examples (L = LMAX = d):
//    802.11   x^7+x^4+1      L=7   TAPS = 7'h48
//    x^15+x^14+1             L=15  TAPS = 15'h4001   (bits 0 and 14)
//    PRBS31   x^31+x^28+1    L=31  TAPS = 31'h40000004
//    V.34     x^23+x^18+1    L=23  TAPS = 23'h420000 (multiplicative)
//  SEED is loaded into s after reset and whenever `sync` is high together with
//  the first word of a frame.
//
//  MODE: 0 additive (out = in ^ prbs, state shifts in prbs - the same operation
//          scrambles and descrambles, use the same TAPS/SEED on both sides)
//        1 multiplicative scrambler    (state shifts in the output)
//        2 multiplicative descrambler  (state shifts in the input; self-
//          synchronising after LMAX bits, no sync needed)
//  MSB_FIRST: 1 = bit DW-1 of a word is first in time, 0 = bit 0 first.
//  PRBS generation: use MODE 0 and feed zeros.
//  `in_valid` is a clock enable; output is registered (1 clock latency).
//
//  The ADVANCED version takes the polynomial, seed, mode and bit order as
//  run-time inputs (and a bypass mode), so one instance serves many standards.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module scrambler #(
    parameter TARGET = "FPGA",
    parameter DW        = 8,                 // bits per clock
    parameter LMAX      = 7,                 // LFSR length (state bits)
    parameter [LMAX-1:0] TAPS = 7'h48,
    parameter [LMAX-1:0] SEED = 7'h7F,
    parameter MODE      = 0,
    parameter MSB_FIRST = 0
) (
    input  wire            clk,
    input  wire            rst,

    input  wire            sync,             // with in_valid: reload SEED before this word
    input  wire            in_valid,
    input  wire [DW-1:0]   in_data,
    output reg             out_valid,
    output reg  [DW-1:0]   out_data
);
    reg [LMAX-1:0] s;

    reg [DW-1:0]   o;
    reg [LMAX-1:0] sn, s0;
    reg            fb, ib, ob;
    integer        t, bi;

    always @* begin
        s0 = sync ? SEED : s;
        sn = s0;
        o  = in_data;
        for (t = 0; t < DW; t = t + 1) begin
            bi = MSB_FIRST ? (DW - 1 - t) : t;
            ib = in_data[bi];
            fb = ^(sn & TAPS);
            ob = ib ^ fb;
            o[bi] = ob;
            if (LMAX > 1) begin
                case (MODE)
                    0:       sn = {sn[LMAX-2:0], fb};
                    1:       sn = {sn[LMAX-2:0], ob};
                    default: sn = {sn[LMAX-2:0], ib};
                endcase
            end else begin
                sn = (MODE == 0) ? fb : (MODE == 1) ? ob : ib;
            end
        end
    end

    always @(posedge clk) begin
        out_valid <= 1'b0;
        if (rst) begin
            s <= SEED; out_data <= 0;
        end else if (in_valid) begin
            s         <= sn;
            out_data  <= o;
            out_valid <= 1'b1;
        end
    end
endmodule
