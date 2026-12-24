// -----------------------------------------------------------------------------
// cordic_rot : fully pipelined CORDIC, rotation mode (1 result / clock).
//
//   (x_out, y_out) = K * Rot(2*pi*phase / 2^PW) * (x_in, y_in),   K = 1.646760
//
//  * Shift-add only: no multipliers, no ROM except the constant arctan table.
//  * Full-circle phase (unsigned, 2^PW = 360 deg). The two MSBs select the
//    quadrant (exact 90-degree pre-rotation), the rest drives the iterations,
//    so convergence is guaranteed over the entire circle.
//  * To get unity gain feed x_in = A/K (K^-1 = 0.607253), y_in = 0 : the outputs
//    are then A*cos(theta), A*sin(theta). nco_dds does exactly this.
//  * G guard bits are carried internally and rounded off at the output.
//  * Latency = ITER + 1 clocks. Free running; in_valid is just delayed.
//  * Output error is about 1 LSB for ITER >= W (a bit worse for very large PW
//    and ITER because arctan entries are quantised to PW bits).
//  * Output is NOT saturated: keep |K * (x_in, y_in)| <= 2^(W-1) - 1.
//  * PW + ZG <= 31, ITER <= 31.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module cordic_rot #(
    parameter TARGET = "FPGA",
    parameter W    = 16,
    parameter PW   = 16,
    parameter ITER = 16,
    parameter G    = 3,   // guard bits on x/y
    parameter ZG   = 4    // extra fractional bits on the angle accumulator
) (
    input  wire                 clk,
    input  wire                 rst,
    input  wire                 in_valid,
    input  wire signed [W-1:0]  x_in,
    input  wire signed [W-1:0]  y_in,
    input  wire        [PW-1:0] phase,
    output wire                 out_valid,
    output wire signed [W-1:0]  x_out,
    output wire signed [W-1:0]  y_out
);
    localparam XW = W + G;
    localparam ZW = PW + ZG;

    reg signed [XW-1:0] xs [0:ITER];
    reg signed [XW-1:0] ys [0:ITER];
    reg signed [ZW-1:0] zs [0:ITER];
    reg [ITER:0]        vs;

    // ---- stage 0 : sign-extend, add guard bits, quadrant pre-rotation ----
    wire signed [XW-1:0] xe = {x_in, {G{1'b0}}};
    wire signed [XW-1:0] ye = {y_in, {G{1'b0}}};

    always @(posedge clk) begin
        case (phase[PW-1:PW-2])
            2'd0: begin xs[0] <=  xe; ys[0] <=  ye; end
            2'd1: begin xs[0] <= -ye; ys[0] <=  xe; end
            2'd2: begin xs[0] <= -xe; ys[0] <= -ye; end
            2'd3: begin xs[0] <=  ye; ys[0] <= -xe; end
        endcase
        zs[0] <= {2'b00, phase[PW-3:0], {ZG{1'b0}}};
    end

    // ---- micro-rotations ----
    genvar i;
    generate
        for (i = 0; i < ITER; i = i + 1) begin : g_it
            wire [31:0] at;
            cordic_atan #(.TARGET(TARGET)) u_atan (.i(i[4:0]), .turns(at));
            wire signed [ZW-1:0] ai = (at + (32'd1 << (31 - ZW))) >> (32 - ZW);

            wire d_pos = ~zs[i][ZW-1];                 // z >= 0 -> rotate +
            wire signed [XW-1:0] xsh = xs[i] >>> i;
            wire signed [XW-1:0] ysh = ys[i] >>> i;

            always @(posedge clk) begin
                xs[i+1] <= d_pos ? xs[i] - ysh : xs[i] + ysh;
                ys[i+1] <= d_pos ? ys[i] + xsh : ys[i] - xsh;
                zs[i+1] <= d_pos ? zs[i] - ai  : zs[i] + ai;
            end
        end
    endgenerate

    // ---- valid pipeline ----
    always @(posedge clk) begin
        if (rst) vs <= 0;
        else     vs <= {vs[ITER-1:0], in_valid};
    end
    assign out_valid = vs[ITER];

    // ---- round off guard bits ----
    localparam signed [XW-1:0] HALF = (G == 0) ? 0 : (1 <<< (G - 1));
    wire signed [XW-1:0] xr = xs[ITER] + HALF;
    wire signed [XW-1:0] yr = ys[ITER] + HALF;
    assign x_out = xr >>> G;
    assign y_out = yr >>> G;
endmodule
