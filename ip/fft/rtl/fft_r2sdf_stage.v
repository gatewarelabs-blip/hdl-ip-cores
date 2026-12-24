// -----------------------------------------------------------------------------
// fft_r2sdf_stage : one radix-2 Single-path Delay Feedback (DIF) stage.
//
//  Block of 2*D samples (D = 2**D_LOG2):
//    first D  : input is stored in the feedback memory, the (twiddled)
//               differences of the previous block are shifted out;
//    last  D  : butterfly with the stored sample: sum goes out, difference
//               is stored for the next block.
//  Each stage scales by 1/2 (no bit growth): X_out = FFT / N overall.
//  Feedback memory = D complex words (read-first RAM, one address).
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module fft_r2sdf_stage #(
    parameter TARGET = "FPGA",
    parameter W      = 16,
    parameter TW     = 16,
    parameter D_LOG2 = 3
) (
    input  wire                 clk,
    input  wire                 rst,
    input  wire                 v_in,
    input  wire signed [W-1:0]  xr_in,
    input  wire signed [W-1:0]  xi_in,
    output reg                  v_out,
    output reg  signed [W-1:0]  xr_out,
    output reg  signed [W-1:0]  xi_out
);
    localparam D = 1 << D_LOG2;

    reg [D_LOG2:0] cnt;                      // 0 .. 2D-1
    wire sel = cnt[D_LOG2];                  // 1 -> butterfly half

    // ---- feedback memory ----
    wire signed [W:0] so_r, so_i;            // memory output (W+1 bits)
    wire signed [W:0] a_r = so_r, a_i = so_i;
    wire signed [W:0] b_r = xr_in, b_i = xi_in;

    wire signed [W+1:0] sum_r  = a_r + b_r;
    wire signed [W+1:0] sum_i  = a_i + b_i;
    wire signed [W:0]   diff_r = a_r - b_r;
    wire signed [W:0]   diff_i = a_i - b_i;

    wire signed [W:0] si_r = sel ? diff_r : b_r;
    wire signed [W:0] si_i = sel ? diff_i : b_i;

    generate
        if (D == 1) begin : g_reg
            reg signed [W:0] mr, mi;
            assign so_r = mr;
            assign so_i = mi;
            always @(posedge clk) if (v_in) begin mr <= si_r; mi <= si_i; end
        end else begin : g_ram
            wire [D_LOG2-1:0] ptr = cnt[D_LOG2-1:0];
            reg signed [W:0] mr [0:D-1];
            reg signed [W:0] mi [0:D-1];
            assign so_r = mr[ptr];
            assign so_i = mi[ptr];
            always @(posedge clk) if (v_in) begin mr[ptr] <= si_r; mi[ptr] <= si_i; end
        end
    endgenerate

    // ---- twiddle multiply on the difference path (first half) ----
    // Pipelined for high clock rates: input/ROM registers, multiplier registers,
    // adder register, then the output register. PIPE = 3 extra enable-steps of latency.
    // Every pipeline register advances only on v_in, like the rest of the stage.
    localparam PIPE = (D_LOG2 == 0) ? 0 : 3;
    wire signed [W-1:0] tw_r, tw_i;
    wire signed [W+1:0] sr_h = (sum_r + 1) >>> 1;
    wire signed [W+1:0] si_h = (sum_i + 1) >>> 1;
    wire [W-1:0] pass_r, pass_i;               // sum path, delayed to match
    wire         pass_sel;
    generate
        if (D_LOG2 == 0) begin : g_notw
            assign tw_r = (so_r + 1) >>> 1;
            assign tw_i = (so_i + 1) >>> 1;
            assign pass_r = sr_h[W-1:0];
            assign pass_i = si_h[W-1:0];
            assign pass_sel = sel;
        end else begin : g_tw
            wire [D_LOG2-1:0] k = cnt[D_LOG2-1:0];
            wire [8:0] addr = k << (9 - D_LOG2);
            wire signed [TW-1:0] c, sn;
            fft_twiddle_rom #(.TARGET(TARGET), .TW(TW)) u_rom (.addr(addr), .cos_o(c), .sin_o(sn));
            // (a + jb) * (c - js) = (ac + bs) + j(bc - as)
            reg signed [W:0]  a_r, a_i;        // stage 1: operands
            reg signed [TW-1:0] c_q, s_q;
            reg signed [W+TW:0] m_rc, m_is, m_ic, m_rs;   // stage 2: products
            localparam PW = W + TW + 2;
            reg signed [PW-1:0] p_r, p_i;      // stage 3: sums with rounding constant
            localparam signed [PW-1:0] RND = {{(PW-1){1'b0}}, 1'b1} << (TW - 1);
            reg [W-1:0] d1r, d2r, d3r, d1i, d2i, d3i;      // sum path delay
            reg [2:0]   dsel;
            always @(posedge clk) if (v_in) begin
                a_r <= so_r; a_i <= so_i; c_q <= c; s_q <= sn;
                m_rc <= a_r * c_q; m_is <= a_i * s_q; m_ic <= a_i * c_q; m_rs <= a_r * s_q;
                p_r  <= m_rc + m_is + RND;
                p_i  <= m_ic - m_rs + RND;
                d1r <= sr_h[W-1:0]; d2r <= d1r; d3r <= d2r;
                d1i <= si_h[W-1:0]; d2i <= d1i; d3i <= d2i;
                dsel <= {dsel[1:0], sel};
            end
            wire signed [PW-1:0] qr = p_r >>> TW;
            wire signed [PW-1:0] qi = p_i >>> TW;
            assign tw_r = qr[W-1:0];
            assign tw_i = qi[W-1:0];
            assign pass_r = d3r;
            assign pass_i = d3i;
            assign pass_sel = dsel[2];
        end
    endgenerate

    // the first PIPE enable-steps carry pipeline fill, not data: do not pass them on
    reg [1:0] fill;
    wire      live = (PIPE == 0) || (fill == PIPE);

    always @(posedge clk) begin
        if (rst) begin
            cnt <= 0; v_out <= 1'b0; xr_out <= 0; xi_out <= 0; fill <= 0;
        end else begin
            v_out <= v_in & live;
            if (v_in) begin
                cnt    <= cnt + 1'b1;
                if (!live) fill <= fill + 1'b1;
                xr_out <= pass_sel ? pass_r : tw_r;
                xi_out <= pass_sel ? pass_i : tw_i;
            end
        end
    end
endmodule
