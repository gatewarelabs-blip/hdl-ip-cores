`timescale 1ns/1ps
module tb_nco_dds;
    localparam PHW = 32, W = 16, PW = 18, N = 6000;
    localparam real PI = 3.14159265358979;

    reg clk = 0, rst = 1, en = 0;
    always #5 clk = ~clk;
    reg [PHW-1:0] ftw = 0, poff = 0;
    wire out_valid;
    wire signed [W-1:0] c, s;

    nco_dds #(.PHW(PHW), .W(W), .PW(PW)) dut (
        .clk(clk), .rst(rst), .en(en), .ftw(ftw), .poff(poff),
        .out_valid(out_valid), .cos_o(c), .sin_o(s));

    // reference phase sequence
    reg [PHW-1:0] acc_m = 0;
    reg [PHW-1:0] ph_q [0:N-1];
    integer n_in = 0, n_out = 0, errors = 0, k;
    real th, ec, es, maxerr = 0.0, sumsq = 0.0, amp;

    always @(negedge clk) if (!rst) begin
        if (n_in < N) begin
            en = (n_in % 7) != 3;            // enable gaps
            if (n_in == 2000) ftw = 32'h0123_4567;
            if (n_in == 4000) begin ftw = 32'hF000_0000; poff = 32'h4000_0000; end
        end else en = 0;
    end

    // model: mirror DUT (acc advances on en, uses pre-add value + poff)
    integer m_cnt = 0;
    always @(posedge clk) if (!rst) begin
        if (en) begin
            ph_q[m_cnt] = acc_m + poff;
            acc_m = acc_m + ftw;
            m_cnt = m_cnt + 1;
        end
        if (n_in < N) n_in = n_in + 1;
    end

    always @(posedge clk) if (out_valid) begin
        th = 2.0 * PI * $itor(ph_q[n_out][PHW-1 -: PW]) / (2.0 ** PW);
        amp = 32767.0 * 0.607 * 1.64676025812107;
        ec = c - amp * $cos(th);
        es = s - amp * $sin(th);
        if (ec < 0) ec = -ec;
        if (es < 0) es = -es;
        if (ec > maxerr) maxerr = ec;
        if (es > maxerr) maxerr = es;
        if (ec > 4.0 || es > 4.0) begin
            errors = errors + 1;
            if (errors < 8) $display("idx %0d got (%0d,%0d) ec=%0f es=%0f", n_out, c, s, ec, es);
        end
        n_out = n_out + 1;
    end

    initial begin
        ftw = 32'h0400_0000;      // fs/64
        repeat (4) @(negedge clk); rst = 0;
        wait (n_in == N);
        repeat (40) @(negedge clk);
        $display("outputs=%0d (expected %0d)  max abs error=%0f LSB", n_out, m_cnt, maxerr);
        if (n_out != m_cnt) errors = errors + 1;
        if (errors == 0) $display("TEST PASSED (nco_dds)");
        else             $display("TEST FAILED (%0d errors)", errors);
        $finish;
    end
    initial begin #3000000; $display("TIMEOUT"); $finish; end
endmodule
