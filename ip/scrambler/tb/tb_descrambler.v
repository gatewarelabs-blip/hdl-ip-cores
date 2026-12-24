`timescale 1ns/1ps
// scrambler -> descrambler round trips, additive and multiplicative (the
// multiplicative one with a deliberately wrong descrambler seed).
module tb_descrambler;
    reg clk = 0, rst = 1;
    always #5 clk = ~clk;
    reg sync = 0, vld = 0;
    reg [7:0] d = 0;
    wire sv_m, sv_a, dv_m, dv_a;
    wire [7:0] sd_m, sd_a, dd_m, dd_a;

    scrambler   #(.DW(8), .LMAX(7), .TAPS(7'h48), .SEED(7'h7F), .MODE(1)) sm (clk, rst, sync, vld, d, sv_m, sd_m);
    descrambler #(.DW(8), .LMAX(7), .TAPS(7'h48), .SEED(7'h11), .MULTIPLICATIVE(1)) dm (clk, rst, 1'b0, sv_m, sd_m, dv_m, dd_m);
    scrambler   #(.DW(8), .LMAX(7), .TAPS(7'h48), .SEED(7'h5A), .MODE(0)) sa (clk, rst, sync, vld, d, sv_a, sd_a);
    descrambler #(.DW(8), .LMAX(7), .TAPS(7'h48), .SEED(7'h5A), .MULTIPLICATIVE(0)) da (clk, rst, sync_d, sv_a, sd_a, dv_a, dd_a);

    reg sync_d = 0;
    always @(posedge clk) sync_d <= sync & vld;     // sync travels with the data (1 clock)

    reg [7:0] x [0:1999];
    integer i, n_in = 0, nm = 0, na = 0, em = 0, ea = 0, scr_diff = 0;

    initial begin
        for (i = 0; i < 2000; i = i + 1) x[i] = $random;
        repeat (4) @(posedge clk); rst = 0;
    end
    always @(negedge clk) if (!rst) begin
        if (n_in < 2000 && (($random & 3) != 0)) begin
            vld = 1; d = x[n_in]; sync = (n_in == 0); n_in = n_in + 1;
        end else begin vld = 0; sync = 0; end
    end
    always @(posedge clk) if (dv_m) begin
        if (nm >= 3 && dd_m !== x[nm]) em = em + 1;     // first words: wrong seed settling
        nm = nm + 1;
    end
    always @(posedge clk) if (dv_a) begin
        if (dd_a !== x[na]) ea = ea + 1;
        na = na + 1;
    end
    always @(posedge clk) if (sv_m && sd_m !== x[nm]) scr_diff = scr_diff + 1;   // scrambler really changes data

    initial begin
        wait (nm >= 2000 && na >= 2000);
        repeat (3) @(posedge clk);
        if (em == 0 && ea == 0 && scr_diff > 500)
            $display("TEST PASSED (descrambler additive + multiplicative round trips)");
        else
            $display("TEST FAILED (mult errs %0d, add errs %0d, scrambled-differs %0d)", em, ea, scr_diff);
        $finish;
    end
    initial begin #20000000; $display("TIMEOUT nm=%0d na=%0d", nm, na); $finish; end
endmodule
