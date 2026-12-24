`timescale 1ns/1ps
module tb_cordic;
    localparam W = 16, PW = 16, ITER = 16, N = 4000;
    localparam real PI = 3.14159265358979;
    localparam real K  = 1.64676025812107;
    localparam real A  = 30000.0;

    reg clk = 0, rst = 1;
    always #5 clk = ~clk;

    reg                 in_valid = 0;
    reg signed [W-1:0]  x_in = 0, y_in = 0;
    reg        [PW-1:0] phase = 0;
    wire                out_valid;
    wire signed [W-1:0] x_out, y_out;

    cordic_rot #(.W(W), .PW(PW), .ITER(ITER)) dut (
        .clk(clk), .rst(rst), .in_valid(in_valid), .x_in(x_in), .y_in(y_in),
        .phase(phase), .out_valid(out_valid), .x_out(x_out), .y_out(y_out));

    real exp_x [0:N-1];
    real exp_y [0:N-1];
    integer n_in = 0, n_out = 0, errors = 0;
    real ex, ey, maxerr = 0.0, e1, e2;
    real th;

    always @(negedge clk) if (!rst && n_in < N) begin
        // random phase, random input vector (x,y) with |K*v| <= A
        phase = $random;
        th = 2.0 * PI * phase / 65536.0;
        // input vector: A/K * (cos a, sin a) for a random angle a
        e1 = 2.0 * PI * ($random & 16'hFFFF) / 65536.0;
        x_in = $rtoi((A / K) * $cos(e1));
        y_in = $rtoi((A / K) * $sin(e1));
        // expected = K * rot(th) * (x_in, y_in)
        exp_x[n_in] = K * ($itor(x_in) * $cos(th) - $itor(y_in) * $sin(th));
        exp_y[n_in] = K * ($itor(x_in) * $sin(th) + $itor(y_in) * $cos(th));
        in_valid = 1;
        n_in = n_in + 1;
    end else in_valid = 0;

    always @(posedge clk) if (out_valid) begin
        e1 = x_out - exp_x[n_out]; if (e1 < 0) e1 = -e1;
        e2 = y_out - exp_y[n_out]; if (e2 < 0) e2 = -e2;
        if (e1 > maxerr) maxerr = e1;
        if (e2 > maxerr) maxerr = e2;
        if (e1 > 4.0 || e2 > 4.0) begin
            errors = errors + 1;
            if (errors < 10) $display("idx %0d got (%0d,%0d) exp (%0f,%0f)", n_out, x_out, y_out, exp_x[n_out], exp_y[n_out]);
        end
        n_out = n_out + 1;
    end

    initial begin
        repeat (4) @(negedge clk); rst = 0;
        wait (n_out == N);
        repeat (3) @(negedge clk);
        $display("max abs error = %0f LSB over %0d random rotations", maxerr, N);
        if (errors == 0) $display("TEST PASSED (cordic_rot)");
        else             $display("TEST FAILED (%0d errors)", errors);
        $finish;
    end
    initial begin #5000000; $display("TIMEOUT"); $finish; end
endmodule
