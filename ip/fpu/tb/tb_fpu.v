// Testbench for fpu: FP32 and BF16 add, subtract and multiply with random input gaps and
// back-pressure. Expected results (tb/fpu_vec.v) come from the exact-rational model tb/fpu_ref.py.
`timescale 1ns/1ps
module tb_fpu_one #(parameter [31:0] FORMAT = "FP32", parameter SEL = 0, parameter W = 32) (
    output reg done, output integer errors, output integer results);
    reg clk = 0;
    always #5 clk = ~clk;
    reg          rst = 1, iv = 0, ordy = 0;
    reg  [1:0]   op = 0;
    reg  [W-1:0] ia = 0, ib = 0;
    wire         ir, ov;
    wire [W-1:0] oy;
    wire [3:0]   of;
    fpu #(.FORMAT(FORMAT)) dut (.clk(clk), .rst(rst), .in_valid(iv), .in_ready(ir), .in_op(op), .in_a(ia),
        .in_b(ib), .out_valid(ov), .out_ready(ordy), .out_y(oy), .out_flags(of));
    fpu_vec v();
    integer i;
    reg [101:0] w;

    always @(posedge clk) if (!rst && ov && ordy) begin
        w = SEL ? v.m1[results] : v.m0[results];
        if (oy !== w[64 +: W] || of !== w[99:96]) begin
            errors = errors + 1;
            if (errors <= 5)
                $display("%s vector %0d: op %0d a %h b %h: got %h flags %b, want %h flags %b",
                         FORMAT, results, w[101:100], w[0 +: W], w[32 +: W], oy, of, w[64 +: W], w[99:96]);
        end
        results = results + 1;
    end
    always @(negedge clk) ordy <= ($random & 7) != 0;

    initial begin
        done = 0; errors = 0; results = 0;
        repeat (5) @(negedge clk);
        rst = 0;
        for (i = 0; i < v.N; i = i + 1) begin
            @(negedge clk);
            while (($random & 7) == 0) @(negedge clk);
            w = SEL ? v.m1[i] : v.m0[i];
            op = w[101:100]; ib = w[32 +: W]; ia = w[0 +: W];
            iv = 1;
            @(posedge clk);
            while (!ir) @(posedge clk);
            @(negedge clk) iv = 0;
        end
        repeat (100) @(posedge clk);
        if (results != v.N) begin errors = errors + 1; $display("%s: %0d of %0d results", FORMAT, results, v.N); end
        done = 1;
    end
endmodule

module tb_fpu;
    wire d0, d1;
    wire [31:0] e0, e1, n0, n1;
    tb_fpu_one #(.FORMAT("FP32"), .SEL(0), .W(32)) t0 (.done(d0), .errors(e0), .results(n0));
    tb_fpu_one #(.FORMAT("BF16"), .SEL(1), .W(16)) t1 (.done(d1), .errors(e1), .results(n1));
    initial begin
        wait (d0 && d1);
        if (e0 + e1 == 0) $display("TEST PASSED (%0d FP32 and %0d BF16 results match the reference model)", n0, n1);
        else              $display("TEST FAILED (%0d errors)", e0 + e1);
        $finish;
    end
    initial begin
        #50000000 $display("TIMEOUT");
        $finish;
    end
endmodule
