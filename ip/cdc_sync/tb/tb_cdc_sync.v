// Self-checking testbench for cdc_sync: checks the exact latency (STAGES clocks), that W-bit
// vectors pass bit-exact, and that the FPGA power-up value is zero (the ASIC target has none). Several W / STAGES combinations.
`timescale 1ns/1ps
module cdc_chk #(parameter W = 1, parameter STAGES = 2, parameter SEED = 1) (input clk, output reg [31:0] errs, output reg fin);
    reg  [W-1:0] d;
    wire [W-1:0] q;
    cdc_sync #(.W(W), .STAGES(STAGES)) dut (.clk(clk), .d(d), .q(q));
    reg [W-1:0] hist [0:STAGES];       // hist[k] = d value k clocks ago
    integer i, n, seed;
    reg [31:0] r;
    initial begin
        errs = 0; fin = 0; d = 0; seed = SEED;
        for (i = 0; i <= STAGES; i = i + 1) hist[i] = 0;
        if (dut.TARGET == "FPGA" && q !== {W{1'b0}}) errs = errs + 1;   // FPGA power-up value (ASIC flops have none)
        for (n = 0; n < 400; n = n + 1) begin
            @(negedge clk);
            r = $random(seed);
            d = r[W-1:0];
        end
        @(negedge clk); fin = 1;
    end
    // q must equal d as it was STAGES posedges earlier
    reg [W-1:0] dq [0:STAGES];
    integer k;
    always @(posedge clk) begin
        for (k = STAGES; k > 0; k = k - 1) dq[k] <= dq[k-1];
        dq[0] <= d;
    end
    reg started = 0;
    always @(negedge clk) begin
        if (!fin && $time > (STAGES + 2) * 10) begin
            if (q !== dq[STAGES-1]) begin
                errs = errs + 1;
                if (errs < 5) $display("  cdc_sync W=%0d STAGES=%0d: q=%h expected %h @%0t", W, STAGES, q, dq[STAGES-1], $time);
            end
        end
    end
endmodule

module tb_cdc_sync;
    reg clk = 0;
    always #5 clk = ~clk;
    wire [31:0] e0, e1, e2, e3;
    wire f0, f1, f2, f3;
    cdc_chk #(.W(1),  .STAGES(2), .SEED(1)) c0 (clk, e0, f0);
    cdc_chk #(.W(8),  .STAGES(3), .SEED(2)) c1 (clk, e1, f1);
    cdc_chk #(.W(16), .STAGES(2), .SEED(3)) c2 (clk, e2, f2);
    cdc_chk #(.W(4),  .STAGES(4), .SEED(4)) c3 (clk, e3, f3);
    initial begin
        wait (f0 && f1 && f2 && f3);
        repeat (4) @(posedge clk);
        if (e0 + e1 + e2 + e3 == 0) $display("TEST PASSED (cdc_sync: 4 configurations, latency = STAGES clocks, data bit-exact)");
        else                         $display("TEST FAILED (cdc_sync: %0d errors)", e0 + e1 + e2 + e3);
        $finish;
    end
    initial begin #200000; $display("TEST FAILED (cdc_sync: TIMEOUT)"); $finish; end
endmodule
