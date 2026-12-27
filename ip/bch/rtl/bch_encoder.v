// -----------------------------------------------------------------------------
// bch_encoder : systematic binary BCH encoder, double-error correcting (t = 2),
//               bit serial. Code length K + 2M bits, K <= 2^M - 1 - 2M (shortened
//               when smaller). Default: BCH(63,51).
//
//  * One data bit per clock (in_valid & in_ready); the K data bits pass through,
//    followed by 2M parity bits, out_last on the final one. Latency 1 clock.
//  * The generator polynomial m1(x) * m3(x) is computed at elaboration from POLY.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module bch_encoder #(
    parameter TARGET = "FPGA",           // "FPGA" or "ASIC": plain logic, identical for both
    parameter M    = 6,                  // field GF(2^M), 4 .. 12
    parameter POLY = 'h43,               // primitive polynomial incl. x^M
    parameter K    = (1 << M) - 1 - 2*M  // data bits per block
) (
    input  wire clk,
    input  wire rst,

    input  wire in_valid,
    input  wire in_data,
    output wire in_ready,

    output reg  out_valid,
    output reg  out_data,
    output reg  out_first,
    output reg  out_last
);
    localparam R  = 2 * M;
    localparam CW = $clog2(K + R + 1);

    function [M-1:0] gfmul;
        input [M-1:0] a, b;
        integer i;
        reg [M:0] t;
        begin
            gfmul = {M{1'b0}};
            for (i = M-1; i >= 0; i = i - 1) begin
                t = {gfmul, 1'b0};
                if (t[M]) t = t ^ POLY;
                gfmul = t[M-1:0] ^ (b[i] ? a : {M{1'b0}});
            end
        end
    endfunction

    // g(x) = POLY(x) * m3(x), m3 = minimal polynomial of alpha^3 (low R coefficients)
    function [R-1:0] genpoly;
        input integer dummy;
        integer i, j;
        reg [M*(M+1)-1:0] c;             // coefficients of m3 in GF(2^M)
        reg [M-1:0]       root;
        reg [R:0]         g;
        begin
            c = 0; c[0] = 1'b1;          // c(x) = 1
            root = 'd8;                  // alpha^3
            for (i = 0; i < M; i = i + 1) begin
                for (j = M; j > 0; j = j - 1)
                    c[j*M +: M] = c[(j-1)*M +: M] ^ gfmul(c[j*M +: M], root);
                c[0 +: M] = gfmul(c[0 +: M], root);
                root = gfmul(root, root);
            end
            g = 0;
            for (j = 0; j <= M; j = j + 1)
                if (c[j*M]) g = g ^ (POLY << j);
            genpoly = g[R-1:0];
        end
    endfunction

    localparam [R-1:0] GEN = genpoly(0);

    reg [R-1:0]  lfsr;
    reg [CW-1:0] cnt;                    // bit index in the codeword
    wire parity = (cnt >= K);
    assign in_ready = !parity;

    wire take = parity || in_valid;
    wire fb   = in_data ^ lfsr[R-1];

    always @(posedge clk) begin
        if (rst) begin
            cnt <= 0; lfsr <= 0; out_valid <= 1'b0;
        end else begin
            out_valid <= take;
            if (take) begin
                if (!parity) lfsr <= {lfsr[R-2:0], 1'b0} ^ (fb ? GEN : {R{1'b0}});
                else         lfsr <= {lfsr[R-2:0], 1'b0};
                cnt <= (cnt == K + R - 1) ? {CW{1'b0}} : cnt + 1'b1;
            end
        end
        out_data  <= parity ? lfsr[R-1] : in_data;
        out_first <= (cnt == 0);
        out_last  <= (cnt == K + R - 1);
    end
endmodule
