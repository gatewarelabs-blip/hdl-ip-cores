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
    wire signed [W-1:0] tw_r, tw_i;          // product / 2, rounded
    generate
        if (D_LOG2 == 0) begin : g_notw
            assign tw_r = (so_r + 1) >>> 1;
            assign tw_i = (so_i + 1) >>> 1;
        end else begin : g_tw
            wire [D_LOG2-1:0] k = cnt[D_LOG2-1:0];
            wire [8:0] addr = k << (9 - D_LOG2);
            wire signed [TW-1:0] c, s;
            fft_twiddle_rom #(.TW(TW)) u_rom (.addr(addr), .cos_o(c), .sin_o(s));
            // (a + jb) * (c - js) = (ac + bs) + j(bc - as)
            wire signed [W+TW+1:0] pr = so_r * c + so_i * s;
            wire signed [W+TW+1:0] pi = so_i * c - so_r * s;
            localparam signed [W+TW+1:0] RND = {{(W+TW+1){1'b0}}, 1'b1} << (TW - 1);
            wire signed [W+TW+1:0] qr = (pr + RND) >>> TW;
            wire signed [W+TW+1:0] qi = (pi + RND) >>> TW;
            assign tw_r = qr[W-1:0];
            assign tw_i = qi[W-1:0];
        end
    endgenerate

    wire signed [W+1:0] sr_h = (sum_r + 1) >>> 1;
    wire signed [W+1:0] si_h = (sum_i + 1) >>> 1;

    always @(posedge clk) begin
        if (rst) begin
            cnt <= 0; v_out <= 1'b0; xr_out <= 0; xi_out <= 0;
        end else begin
            v_out <= v_in;
            if (v_in) begin
                cnt    <= cnt + 1'b1;
                xr_out <= sel ? sr_h[W-1:0] : tw_r;
                xi_out <= sel ? si_h[W-1:0] : tw_i;
            end
        end
    end
endmodule
