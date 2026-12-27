// -----------------------------------------------------------------------------
// matmul (BASIC) : N x N weight-stationary systolic matrix multiplier, INT8,
//                  AXI-Stream in and out.
//
//  * One packet computes C = A * B with B of size N x N and A of size M x N,
//    for any M >= 1. First N beats: the rows of B (weights). Every later beat:
//    one row of A; TLAST marks the last one. One row of C comes out per row of A.
//  * Each beat carries N signed bytes, element 0 in bits [7:0].
//    Output elements are signed 32 bit (exact, no saturation or rounding).
//  * One multiply-accumulate per PE per clock; one A row per clock.
//  * The array never stalls: an A row is accepted only when the output FIFO has
//    room for its result, so back-pressure has no large clock-enable net.
//
//  The ADVANCED version adds run-time matrix sizes with tiling and BF16 / FP8.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module matmul #(
    parameter TARGET = "FPGA",
    parameter N      = 4                     // array size, 2 .. 64
) (
    input  wire              clk,
    input  wire              rst,

    input  wire [N*8-1:0]    s_axis_tdata,
    input  wire              s_axis_tvalid,
    output wire              s_axis_tready,
    input  wire              s_axis_tlast,

    output wire [N*32-1:0]   m_axis_tdata,
    output wire              m_axis_tvalid,
    input  wire              m_axis_tready,
    output wire              m_axis_tlast
);
    localparam AW    = 16 + $clog2(N);       // exact sum of N INT8 products
    localparam LAT   = 2*N;                  // input edge -> aligned row
    localparam FA    = $clog2(LAT + 4);
    localparam DEPTH = 1 << FA;
    localparam RW    = $clog2(N);

    // ------------------------------------------------------------ control
    reg              run;                    // 0: loading B, 1: streaming A
    reg [RW-1:0]     wrow;
    reg [LAT:0]      vp, lp;                 // valid / last delay line
    reg [FA:0]       used;                   // rows in the array or in the FIFO

    assign s_axis_tready = !rst && (run ? (used < DEPTH) : (vp == 0));
    wire take   = s_axis_tvalid && s_axis_tready;
    wire take_a = take && run;
    wire pop    = m_axis_tvalid && m_axis_tready;

    always @(posedge clk) begin
        if (rst) begin
            run <= 1'b0; wrow <= 0; vp <= 0; lp <= 0; used <= 0;
        end else begin
            vp   <= {vp[LAT-1:0], take_a};
            lp   <= {lp[LAT-1:0], take_a && s_axis_tlast};
            used <= used + {{FA{1'b0}}, take_a} - {{FA{1'b0}}, pop};
            if (take && !run) begin
                if (s_axis_tlast)      wrow <= 0;                 // short packet: discard
                else if (wrow == N-1)  begin wrow <= 0; run <= 1'b1; end
                else                   wrow <= wrow + 1'b1;
            end
            if (take_a && s_axis_tlast) run <= 1'b0;
        end
    end

    // ------------------------------------------------------------ array
    wire signed [7:0]    ah [0:N-1][0:N];    // operand travelling right
    wire signed [AW-1:0] sv [0:N][0:N-1];    // partial sum travelling down

    genvar k, j;
    generate
        for (k = 0; k < N; k = k + 1) begin : g_row
            // input skew: lane k enters k clocks late
            if (k == 0) begin : g_nosk
                assign ah[k][0] = s_axis_tdata[7:0];
            end else begin : g_sk
                reg [k*8-1:0] sk;
                always @(posedge clk) sk <= {sk, s_axis_tdata[k*8 +: 8]};
                assign ah[k][0] = sk[k*8-1 -: 8];
            end
            for (j = 0; j < N; j = j + 1) begin : g_pe
                reg signed [7:0]    w, a;
                reg signed [15:0]   p;
                reg signed [AW-1:0] s;
                always @(posedge clk) begin
                    if (take && !run && wrow == k) w <= s_axis_tdata[j*8 +: 8];
                    a <= ah[k][j];
                    p <= a * w;
                    s <= sv[k][j] + p;
                end
                assign ah[k][j+1] = a;
                assign sv[k+1][j] = s;
            end
        end
    endgenerate

    // ------------------------------------------------------------ output
    wire [N*32-1:0] row;
    generate
        for (j = 0; j < N; j = j + 1) begin : g_col
            wire signed [AW-1:0] d;
            assign sv[0][j] = {AW{1'b0}};
            if (j == N-1) begin : g_nodk
                assign d = sv[N][j];
            end else begin : g_dk
                reg [(N-1-j)*AW-1:0] dk;
                always @(posedge clk) dk <= {dk, sv[N][j]};
                assign d = dk[(N-1-j)*AW-1 -: AW];
            end
            assign row[j*32 +: 32] = {{(32-AW){d[AW-1]}}, d};
        end
    endgenerate

    reg [N*32:0]   fifo [0:DEPTH-1];
    reg [FA:0]     wp, rp;
    wire           push = vp[LAT];
    always @(posedge clk) begin
        if (push) fifo[wp[FA-1:0]] <= {lp[LAT], row};
        if (rst) begin
            wp <= 0; rp <= 0;
        end else begin
            if (push) wp <= wp + 1'b1;
            if (pop)  rp <= rp + 1'b1;
        end
    end
    assign m_axis_tvalid = (wp != rp);
    assign {m_axis_tlast, m_axis_tdata} = fifo[rp[FA-1:0]];
endmodule
