// -----------------------------------------------------------------------------
// bch_decoder : binary BCH decoder for bch_encoder, corrects any 1 or 2 bit errors
//               in a block of K + 2M bits (bit serial).
//
//  * One received bit per clock (in_valid & in_ready).
//  * After the block, the corrected K data bits come out contiguously (out_valid,
//    out_last). When the search over the whole block is finished, stat_valid pulses
//    with stat_nerr (errors found, parity bits included) and stat_fail = 1 when the
//    error pattern is detected as uncorrectable. Not every pattern of 3 or more
//    errors can be detected.
//  * One block at a time: in_ready is low while a block is being corrected
//    (K + 2M + 4 clocks), so throughput is about half a bit per clock.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module bch_decoder #(
    parameter TARGET = "FPGA",           // "FPGA" (block buffer in RAM) or "ASIC"
    parameter M    = 6,
    parameter POLY = 'h43,
    parameter K    = (1 << M) - 1 - 2*M
) (
    input  wire       clk,
    input  wire       rst,

    input  wire       in_valid,
    input  wire       in_data,
    output wire       in_ready,

    output reg        out_valid,
    output reg        out_data,
    output reg        out_first,
    output reg        out_last,

    output reg        stat_valid,
    output reg  [1:0] stat_nerr,
    output reg        stat_fail
);
    localparam N  = K + 2 * M;
    localparam CW = $clog2(N + 1);

    function [M-1:0] mulx;
        input [M-1:0] a;
        reg [M:0] t;
        begin
            t = {a, 1'b0};
            if (t[M]) t = t ^ POLY;
            mulx = t[M-1:0];
        end
    endfunction

    function [M-1:0] gfmul;
        input [M-1:0] a, b;
        integer i;
        begin
            gfmul = {M{1'b0}};
            for (i = M-1; i >= 0; i = i - 1)
                gfmul = mulx(gfmul) ^ (b[i] ? a : {M{1'b0}});
        end
    endfunction

    function [M-1:0] alpha_pow;
        input integer e;
        integer i;
        begin
            alpha_pow = 1;
            for (i = 0; i < e; i = i + 1) alpha_pow = mulx(alpha_pow);
        end
    endfunction

    // search starts at degree N-1: x = alpha^-(N-1) = alpha^(2^M - N)
    localparam integer S0 = (1 << M) - N;
    localparam [M-1:0] X1 = alpha_pow(S0 % ((1 << M) - 1));
    localparam [M-1:0] X2 = alpha_pow((2 * S0) % ((1 << M) - 1));

    localparam [2:0] RECV = 0, C1 = 1, C2 = 2, C3 = 3, SEARCH = 4, DONE = 5;
    reg [2:0]    st;
    reg [CW-1:0] cnt;
    reg [M-1:0]  s1, s3, s1sq, q2, l1, l2, t1, t2;
    reg [1:0]    nroot, ndeg;
    reg          bad;

    reg          buffer [0:(1 << M) - 1];
    reg          rd_bit;

    assign in_ready = (st == RECV);
    wire   take = in_valid && in_ready;

    always @(posedge clk) begin
        if (take && cnt < K) buffer[cnt[M-1:0]] <= in_data;
        rd_bit <= buffer[cnt[M-1:0]];
    end

    wire root = ((s1 ^ t1 ^ t2) == {M{1'b0}}) && !bad;     // Lambda(x) = s1 + s1^2 x + (s3 + s1^3) x^2
    reg  p_valid, p_first, p_last, p_root;

    always @(posedge clk) begin
        stat_valid <= 1'b0;
        p_valid    <= 1'b0;
        if (rst) begin
            st <= RECV; cnt <= 0; s1 <= 0; s3 <= 0;
        end else begin
            case (st)
            RECV: if (take) begin
                s1 <= mulx(s1) ^ {{(M-1){1'b0}}, in_data};
                s3 <= mulx(mulx(mulx(s3))) ^ {{(M-1){1'b0}}, in_data};
                if (cnt == N - 1) begin cnt <= 0; st <= C1; end
                else cnt <= cnt + 1'b1;
            end
            C1: begin s1sq <= gfmul(s1, s1); st <= C2; end
            C2: begin q2 <= s3 ^ gfmul(s1sq, s1); st <= C3; end
            C3: begin
                t1    <= gfmul(s1sq, X1);
                t2    <= gfmul(q2, X2);
                ndeg  <= (s1 == 0) ? 2'd0 : (q2 == 0) ? 2'd1 : 2'd2;
                bad   <= (s1 == 0) && (s3 != 0);
                nroot <= 2'd0;
                if (s1 == 0) begin t1 <= 0; t2 <= 0; bad <= 1'b1; end   // Lambda = 0: flip nothing
                st <= SEARCH;
            end
            SEARCH: begin
                p_valid <= (cnt < K);
                p_first <= (cnt == 0);
                p_last  <= (cnt == K - 1);
                p_root  <= root;
                if (root && nroot != 2'd3) nroot <= nroot + 1'b1;
                t1 <= mulx(t1);
                t2 <= mulx(mulx(t2));
                if (cnt == N - 1) begin cnt <= 0; st <= DONE; end
                else cnt <= cnt + 1'b1;
            end
            DONE: begin
                stat_valid <= 1'b1;
                stat_nerr  <= nroot;
                stat_fail  <= (s1 == 0) ? (s3 != 0) : (nroot != ndeg);
                s1 <= 0; s3 <= 0;
                st <= RECV;
            end
            default: st <= RECV;
            endcase
        end
        out_valid <= p_valid && !rst;
        out_data  <= rd_bit ^ p_root;
        out_first <= p_first;
        out_last  <= p_last;
    end
endmodule
