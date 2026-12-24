// -----------------------------------------------------------------------------
// duc : Digital Up-Converter, the transmit-side counterpart of `ddc`.
//
//   complex baseband I/Q -> CIC interpolation (x R) -> x [cos(wL n), -sin(wL n)]
//                                                      -> real IF/RF samples
//
//      out[n] = I[n]*cos(theta[n]) - Q[n]*sin(theta[n])
//
//  * Two CIC interpolators (N stages, ratio R, unity DC gain for power-of-two R).
//    Follow the baseband source with a pulse-shaping / compensation FIR at the
//    low rate (see fir_filter) to remove the CIC droop.
//  * Quadrature NCO (CORDIC based, tuned by `ftw`, 32-bit => sub-Hz steps) and a
//    mixer with two W x W multipliers (2 DSP slices), rounded and saturated.
//  * Pull-style timing, same as cic_interpolator:
//      en       high-rate output sample strobe (one out_data per en pulse)
//      in_req   high when the next en pulse consumes in_i / in_q; present the
//               next baseband sample and keep it stable while in_req is high.
//  * Latency from en to out_valid: ITER + 6 clocks.
//
//  The ADVANCED version makes ratio, scaling and LO phase run-time inputs and
//  adds a complex (I/Q) output for quadrature DACs.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module duc #(
    parameter TARGET = "FPGA",
    parameter W      = 16,
    parameter PHW    = 32,
    parameter ITER   = 16,
    parameter CIC_N  = 4,
    parameter CIC_R  = 16                 // interpolation ratio (power of two -> unity gain)
) (
    input  wire                 clk,
    input  wire                 rst,
    input  wire [PHW-1:0]       ftw,           // LO frequency word (changeable any time)
    input  wire                 en,
    output wire                 in_req,
    input  wire signed [W-1:0]  in_i,
    input  wire signed [W-1:0]  in_q,
    output reg                  out_valid,
    output reg  signed [W-1:0]  out_data
);
    localparam LAT = ITER + 2;                 // nco_dds latency (en -> out_valid)

    wire                lo_valid;
    wire signed [W-1:0] lo_cos, lo_sin;
    nco_dds #(.TARGET(TARGET), .PHW(PHW), .W(W), .PW(18), .ITER(ITER)) u_nco (
        .clk(clk), .rst(rst), .en(en), .ftw(ftw), .poff({PHW{1'b0}}),
        .out_valid(lo_valid), .cos_o(lo_cos), .sin_o(lo_sin));

    wire cv_i, cv_q, rq_q;
    wire signed [W-1:0] ci, cq;
    cic_interpolator #(.TARGET(TARGET), .W(W), .N(CIC_N), .R(CIC_R), .OUT_W(W)) u_cic_i (
        .clk(clk), .rst(rst), .en(en), .in_req(in_req), .in_data(in_i), .out_valid(cv_i), .out_data(ci));
    cic_interpolator #(.TARGET(TARGET), .W(W), .N(CIC_N), .R(CIC_R), .OUT_W(W)) u_cic_q (
        .clk(clk), .rst(rst), .en(en), .in_req(rq_q), .in_data(in_q), .out_valid(cv_q), .out_data(cq));

    // align the interpolated baseband with the LO (CIC output appears 1 clock after en)
    localparam DL = LAT - 1;
    reg signed [W-1:0] di [0:DL-1];
    reg signed [W-1:0] dq [0:DL-1];
    integer k;
    always @(posedge clk) begin
        di[0] <= ci;  dq[0] <= cq;
        for (k = 1; k < DL; k = k + 1) begin di[k] <= di[k-1]; dq[k] <= dq[k-1]; end
    end
    wire signed [W-1:0] i_al = di[DL-1];
    wire signed [W-1:0] q_al = dq[DL-1];

    // mixer: out = I*cos - Q*sin, rounded, saturated. Four register stages (operands,
    // products, difference, saturated result) so the multipliers run at the full clock.
    reg signed [W-1:0]   a_r, b_r, c_r, d_r;
    reg signed [2*W-1:0] m1, m2;
    reg signed [2*W:0]   mixr;
    reg [2:0]            vpipe;
    localparam signed [2*W:0] RNDC = (1 <<< (W - 2));
    localparam signed [2*W:0] MAXV = (1 <<< (W - 1)) - 1;
    localparam signed [2*W:0] MINV = -(1 <<< (W - 1));
    wire signed [2*W:0] rnd = mixr >>> (W - 1);
    always @(posedge clk) begin
        a_r <= i_al; b_r <= lo_cos; c_r <= q_al; d_r <= lo_sin;     // stage 1
        m1  <= a_r * b_r; m2 <= c_r * d_r;                            // stage 2
        mixr <= m1 - m2 + RNDC;                                       // stage 3
        out_data  <= (rnd > MAXV) ? MAXV[W-1:0] : (rnd < MINV) ? MINV[W-1:0] : rnd[W-1:0];   // stage 4
        vpipe <= rst ? 3'b000 : {vpipe[1:0], lo_valid};
        out_valid <= rst ? 1'b0 : vpipe[2];
    end
endmodule
