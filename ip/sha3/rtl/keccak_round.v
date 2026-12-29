// -----------------------------------------------------------------------------
// keccak_round : one round of Keccak-f[1600] (FIPS 202), combinational.
//                Lane (x,y) is bits [64*(x+5*y) +: 64].
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module keccak_round (
    input  wire [1599:0] a,
    input  wire [4:0]    ri,       // round index 0..23
    output reg  [1599:0] y
);
    function [63:0] rc;
        input [4:0] i;
        case (i)
            5'd0 : rc = 64'h0000000000000001; 5'd1 : rc = 64'h0000000000008082;
            5'd2 : rc = 64'h800000000000808a; 5'd3 : rc = 64'h8000000080008000;
            5'd4 : rc = 64'h000000000000808b; 5'd5 : rc = 64'h0000000080000001;
            5'd6 : rc = 64'h8000000080008081; 5'd7 : rc = 64'h8000000000008009;
            5'd8 : rc = 64'h000000000000008a; 5'd9 : rc = 64'h0000000000000088;
            5'd10: rc = 64'h0000000080008009; 5'd11: rc = 64'h000000008000000a;
            5'd12: rc = 64'h000000008000808b; 5'd13: rc = 64'h800000000000008b;
            5'd14: rc = 64'h8000000000008089; 5'd15: rc = 64'h8000000000008003;
            5'd16: rc = 64'h8000000000008002; 5'd17: rc = 64'h8000000000000080;
            5'd18: rc = 64'h000000000000800a; 5'd19: rc = 64'h800000008000000a;
            5'd20: rc = 64'h8000000080008081; 5'd21: rc = 64'h8000000000008080;
            5'd22: rc = 64'h0000000080000001; 5'd23: rc = 64'h8000000080008008;
            default: rc = 64'h0;
        endcase
    endfunction

    // rotation offsets of rho, lane index x + 5*y
    function integer rho;
        input integer i;
        case (i)
             0: rho = 0;   1: rho = 1;   2: rho = 62;  3: rho = 28;  4: rho = 27;
             5: rho = 36;  6: rho = 44;  7: rho = 6;   8: rho = 55;  9: rho = 20;
            10: rho = 3;  11: rho = 10; 12: rho = 43; 13: rho = 25; 14: rho = 39;
            15: rho = 41; 16: rho = 45; 17: rho = 15; 18: rho = 21; 19: rho = 8;
            20: rho = 18; 21: rho = 2;  22: rho = 61; 23: rho = 56; default: rho = 14;
        endcase
    endfunction

    // one block (not 25 separate assignments) so that chained rounds also simulate quickly
    reg [63:0]  c [0:4], d [0:4], b [0:24];
    reg [127:0] w;
    integer x, j;
    always @* begin
        for (x = 0; x < 5; x = x + 1)
            c[x] = a[64*x +: 64] ^ a[64*(x+5) +: 64] ^ a[64*(x+10) +: 64] ^ a[64*(x+15) +: 64] ^ a[64*(x+20) +: 64];
        for (x = 0; x < 5; x = x + 1)
            d[x] = c[(x+4)%5] ^ {c[(x+1)%5][62:0], c[(x+1)%5][63]};
        for (j = 0; j < 25; j = j + 1) begin                  // theta, rho (rotate left), pi
            w = {2{a[64*j +: 64] ^ d[j%5]}} << rho(j);
            b[(j/5) + 5*((2*(j%5) + 3*(j/5)) % 5)] = w[127:64];
        end
        for (j = 0; j < 25; j = j + 1)                        // chi
            y[64*j +: 64] = b[j] ^ (~b[(j%5 + 1)%5 + 5*(j/5)] & b[(j%5 + 2)%5 + 5*(j/5)]);
        y[63:0] = y[63:0] ^ rc(ri);                           // iota
    end
endmodule
