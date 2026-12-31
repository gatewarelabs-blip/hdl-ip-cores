// -----------------------------------------------------------------------------
// fpu : floating-point add, subtract and multiply, FP32 or BF16.
//
//  * FORMAT selects the format at build time: "FP32" (32-bit) or "BF16" (16-bit).
//  * in_op: 0 a+b, 1 a-b, 2 a*b (3 is reserved and behaves as a+b).
//  * One operation per clock, fixed latency of 8 clocks when out_ready stays high.
//  * IEEE 754 round-to-nearest-even; subnormal inputs and outputs are supported
//    (no flush to zero). Every NaN result is the canonical quiet NaN.
//  * out_flags = {invalid, overflow, underflow, inexact}, per result.
//    Underflow means: exact result below the smallest normal number AND inexact.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module fpu #(
    parameter TARGET = "FPGA",           // "FPGA" or "ASIC" (same logic, no memories)
    parameter [31:0] FORMAT = "FP32",    // "FP32" or "BF16"
    parameter W = (FORMAT == "BF16") ? 16 : 32     // derived: do not override
) (
    input  wire         clk,
    input  wire         rst,
    input  wire         in_valid,
    output wire         in_ready,
    input  wire [1:0]   in_op,
    input  wire [W-1:0] in_a,
    input  wire [W-1:0] in_b,
    output reg          out_valid,
    input  wire         out_ready,
    output reg  [W-1:0] out_y,
    output reg  [3:0]   out_flags
);
    localparam MW  = W - 9;              // stored mantissa bits
    localparam SIG = MW + 1;             // with the hidden bit
    localparam N   = 2 * SIG;            // width of the unrounded result
    localparam [W-1:0] QNAN = {1'b0, {8{1'b1}}, 1'b1, {(MW-1){1'b0}}};
    localparam [W-2:0] INF  = {{8{1'b1}}, {MW{1'b0}}};
    localparam [W-2:0] MAXF = {{7{1'b1}}, 1'b0, {MW{1'b1}}};

    wire ce = out_ready || !out_valid;
    assign in_ready = ce && !rst;

    // ---- stage 1: unpack and classify
    reg           v1, sa1, sb1, an1, bn1, asn1, bsn1, ai1, bi1, az1, bz1, mul1;
    reg [7:0]     ea1, eb1;
    reg [SIG-1:0] ma1, mb1;

    wire [7:0]    xa = in_a[W-2:MW], xb = in_b[W-2:MW];
    wire [MW-1:0] fa = in_a[MW-1:0], fb = in_b[MW-1:0];

    always @(posedge clk) begin
        if (ce) begin
            v1   <= in_valid && in_ready;
            mul1 <= (in_op == 2'd2);
            sa1  <= in_a[W-1];
            sb1  <= in_b[W-1] ^ (in_op == 2'd1);
            an1  <= (&xa) && (fa != 0);   bn1  <= (&xb) && (fb != 0);
            asn1 <= (&xa) && (fa != 0) && !fa[MW-1];
            bsn1 <= (&xb) && (fb != 0) && !fb[MW-1];
            ai1  <= (&xa) && (fa == 0);   bi1  <= (&xb) && (fb == 0);
            az1  <= (xa == 0) && (fa == 0); bz1 <= (xb == 0) && (fb == 0);
            ea1  <= (xa == 0) ? 8'd1 : xa;  eb1 <= (xb == 0) ? 8'd1 : xb;
            ma1  <= {xa != 0, fa};          mb1 <= {xb != 0, fb};
        end
        if (rst) v1 <= 0;
    end

    wire infsub = !mul1 && ai1 && bi1 && (sa1 != sb1);
    wire mulbad = mul1 && ((ai1 && bz1) || (bi1 && az1));
    wire c_nan  = an1 || bn1 || infsub || mulbad;
    wire c_nv   = asn1 || bsn1 || infsub || mulbad;
    wire c_inf  = !c_nan && (ai1 || bi1);
    wire c_isg  = mul1 ? (sa1 ^ sb1) : ai1 ? sa1 : sb1;
    wire swap   = {eb1, mb1} > {ea1, ma1};

    // ---- stage 2: order by magnitude (adder), first multiplier register
    reg                v2, mul2, nan2, nv2, inf2, isg2, zsg2, sx2, eff2;
    reg [7:0]          ex2;
    reg [8:0]          diff2;
    reg [SIG-1:0]      mx2, my2;
    reg signed [10:0]  me2;
    // ---- stage 3: align, collecting the sticky bit
    reg                v3, mul3, nan3, nv3, inf3, isg3, zsg3, sx3, eff3;
    reg [7:0]          ex3;
    reg [SIG+2:0]      mx3, my3;
    reg signed [10:0]  me3;
    // ---- stage 4: add or subtract
    reg                v4, mul4, nan4, nv4, inf4, isg4, zsg4, sx4;
    reg [7:0]          ex4;
    reg [SIG+3:0]      sum4;
    reg signed [10:0]  me4;
    // ---- stage 5: choose adder or multiplier result
    reg                v5, nan5, nv5, inf5, sg5, zsg5;
    reg [N-1:0]        mag5;
    reg signed [10:0]  e5;                 // exponent of mag5[N-1]

    (* use_dsp = "auto" *) reg [N-1:0] p2;
    reg [N-1:0] p3, p4;

    wire [4:0]         sh    = (diff2 > SIG + 3) ? SIG + 3 : diff2[4:0];
    wire [2*SIG+5:0]   ywide = {my2, 3'd0, {(SIG+3){1'b0}}} >> sh;

    always @(posedge clk) begin
        if (ce) begin
            v2 <= v1; mul2 <= mul1; nan2 <= c_nan; nv2 <= c_nv; inf2 <= c_inf; isg2 <= c_isg;
            zsg2  <= mul1 ? (sa1 ^ sb1) : (sa1 == sb1) && sa1;
            sx2   <= swap ? sb1 : sa1;
            eff2  <= sa1 ^ sb1;
            ex2   <= swap ? eb1 : ea1;
            diff2 <= swap ? {1'b0, eb1} - {1'b0, ea1} : {1'b0, ea1} - {1'b0, eb1};
            mx2   <= swap ? mb1 : ma1;
            my2   <= swap ? ma1 : mb1;
            me2   <= $signed({3'd0, ea1}) + $signed({3'd0, eb1}) - 11'sd253;
            p2    <= ma1 * mb1;

            v3 <= v2; mul3 <= mul2; nan3 <= nan2; nv3 <= nv2; inf3 <= inf2; isg3 <= isg2; zsg3 <= zsg2;
            sx3 <= sx2; eff3 <= eff2; ex3 <= ex2; me3 <= me2; p3 <= p2;
            mx3 <= {mx2, 3'd0};
            my3 <= {ywide[2*SIG+5:SIG+4], ywide[SIG+3] | (|ywide[SIG+2:0])};

            v4 <= v3; mul4 <= mul3; nan4 <= nan3; nv4 <= nv3; inf4 <= inf3; isg4 <= isg3; zsg4 <= zsg3;
            sx4 <= sx3; ex4 <= ex3; me4 <= me3; p4 <= p3;
            sum4 <= eff3 ? {1'b0, mx3} - {1'b0, my3} : {1'b0, mx3} + {1'b0, my3};

            v5 <= v4; nan5 <= nan4; nv5 <= nv4; inf5 <= inf4; zsg5 <= zsg4;
            sg5  <= (inf4 || mul4) ? isg4 : sx4;
            mag5 <= mul4 ? p4 : {sum4, {(N-SIG-4){1'b0}}};
            e5   <= mul4 ? me4 : $signed({3'd0, ex4}) - 11'sd126;
        end
        if (rst) begin
            v2 <= 0; v3 <= 0; v4 <= 0; v5 <= 0;
        end
    end

    // ---- stage 6: count leading zeros
    reg [5:0] lz;
    integer i;
    always @* begin
        lz = N;
        for (i = 0; i < N; i = i + 1)
            if (mag5[i]) lz = N - 1 - i;
    end

    reg                v6, nan6, nv6, inf6, s6, zs6, zero6;
    reg signed [10:0]  e6, room6;          // room: how far the value is above the smallest normal
    reg [N-1:0]        m6;
    reg [5:0]          lz6;

    // ---- stage 7: shift into place (left to normalise, right for deep underflow)
    wire               left  = (room6 >= 0);
    wire               full  = left && (room6 >= $signed({5'd0, lz6}));
    wire [5:0]         lsh   = full ? lz6 : room6[5:0];
    wire signed [10:0] below = -room6;
    wire [5:0]         rsh   = (below > $signed({1'b0, 10'd0 + N})) ? N : below[5:0];
    wire [2*N-1:0]     rwide = {m6, {N{1'b0}}} >> rsh;

    reg                v7, nan7, nv7, inf7, s7, zs7, zero7, tiny7, st7;
    reg signed [10:0]  ee7;                // result exponent minus the smallest normal exponent
    reg [N-1:0]        m7;

    // ---- stage 8: round and pack
    wire [SIG-1:0] kept  = m7[N-1:N-SIG];
    wire           g     = m7[N-SIG-1];
    wire           rest  = (|m7[N-SIG-2:0]) || st7;
    wire           nx    = g || rest;
    wire           inc   = g && (rest || kept[0]);
    wire [31:0]    base  = {24'd0, ee7[7:0]} << MW;
    wire [31:0]    code  = base + kept + inc;
    wire           over  = (ee7 > 11'sd255) || (code >= {1'b0, INF});

    reg [W-1:0] res;
    reg [3:0]   flg;
    always @* begin
        flg = {nv7, 3'b000};
        if (nan7)       res = QNAN;
        else if (inf7)  res = {s7, INF};
        else if (zero7) res = {zs7, {(W-1){1'b0}}};
        else if (over) begin
            res = {s7, INF};
            flg = {nv7, 3'b101};
        end else begin
            res = {s7, code[W-2:0]};
            flg = {nv7, 1'b0, tiny7 && nx, nx};
        end
    end

    always @(posedge clk) begin
        if (ce) begin
            nan6 <= nan5; nv6 <= nv5; inf6 <= inf5; s6 <= sg5; zs6 <= zsg5;
            m6 <= mag5; lz6 <= lz; zero6 <= (mag5 == 0);
            e6 <= e5; room6 <= e5 + 11'sd126;

            nan7 <= nan6; nv7 <= nv6; inf7 <= inf6; s7 <= s6; zs7 <= zs6; zero7 <= zero6;
            m7    <= left ? (m6 << lsh) : rwide[2*N-1:N];
            st7   <= !left && (|rwide[N-1:0]);
            ee7   <= full ? (room6 - $signed({5'd0, lz6})) : 11'sd0;
            tiny7 <= !full && !zero6;

            out_y     <= res;
            out_flags <= flg;
        end
        if (rst) begin
            v6 <= 0; v7 <= 0; out_valid <= 0;
        end else if (ce) begin
            v6 <= v5; v7 <= v6; out_valid <= v7;
        end
    end
endmodule
