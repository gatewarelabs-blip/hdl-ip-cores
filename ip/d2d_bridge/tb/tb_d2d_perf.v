// Latency of one access, both chips at 300 MHz, 1.7 ns link delay, ready slaves.
`timescale 1ns/1ps
module d2d_perf_pair #(parameter LANES = 16) (input wire start, output reg done);
    reg clk = 0, clkb = 0, aresetn = 0;
    always #1.666 clk = ~clk;
    initial begin #0.9; forever #1.666 clkb = ~clkb; end
    wire ab_clk, ba_clk; wire [LANES-1:0] ab_d, ba_d; wire ab_f, ba_f;
    wire ab_rclk, ba_rclk; wire [LANES-1:0] ab_rd, ba_rd; wire ab_rf, ba_rf;
    d2d_link_model #(.W(LANES), .FW(1)) l_ab (.tx_clk(ab_clk), .tx_data(ab_d), .tx_frame(ab_f), .rx_clk(ab_rclk), .rx_data(ab_rd), .rx_frame(ab_rf));
    d2d_link_model #(.W(LANES), .FW(1)) l_ba (.tx_clk(ba_clk), .tx_data(ba_d), .tx_frame(ba_f), .rx_clk(ba_rclk), .rx_data(ba_rd), .rx_frame(ba_rf));
    reg awv = 0, arv = 0;
    wire awr, wr, arr, bv, rv, m_awv, m_wv, m_arv;
    reg mbv = 0, mrv = 0;
    wire mbr, mrr;
    d2d_bridge #(.LANES(LANES)) u_a (.clk(clk), .aresetn(aresetn),
        .s_axil_awaddr(32'h10), .s_axil_awvalid(awv), .s_axil_awready(awr), .s_axil_wdata(32'h1234),
        .s_axil_wstrb(4'hF), .s_axil_wvalid(awv), .s_axil_wready(wr), .s_axil_bresp(), .s_axil_bvalid(bv),
        .s_axil_bready(1'b1), .s_axil_araddr(32'h10), .s_axil_arvalid(arv), .s_axil_arready(arr),
        .s_axil_rdata(), .s_axil_rresp(), .s_axil_rvalid(rv), .s_axil_rready(1'b1),
        .m_axil_awaddr(), .m_axil_awvalid(), .m_axil_awready(1'b1), .m_axil_wdata(), .m_axil_wstrb(),
        .m_axil_wvalid(), .m_axil_wready(1'b1), .m_axil_bresp(2'b0), .m_axil_bvalid(1'b0), .m_axil_bready(),
        .m_axil_araddr(), .m_axil_arvalid(), .m_axil_arready(1'b1), .m_axil_rdata(32'h0), .m_axil_rresp(2'b0),
        .m_axil_rvalid(1'b0), .m_axil_rready(),
        .link_tx_clk(ab_clk), .link_tx_data(ab_d), .link_tx_frame(ab_f), .rclk(ba_rclk),
        .link_rx_data(ba_rd), .link_rx_frame(ba_rf), .stat_crc_errors(), .stat_timeouts());
    d2d_bridge #(.LANES(LANES)) u_b (.clk(clkb), .aresetn(aresetn),
        .s_axil_awaddr(32'h0), .s_axil_awvalid(1'b0), .s_axil_awready(), .s_axil_wdata(32'h0),
        .s_axil_wstrb(4'h0), .s_axil_wvalid(1'b0), .s_axil_wready(), .s_axil_bresp(), .s_axil_bvalid(),
        .s_axil_bready(1'b1), .s_axil_araddr(32'h0), .s_axil_arvalid(1'b0), .s_axil_arready(),
        .s_axil_rdata(), .s_axil_rresp(), .s_axil_rvalid(), .s_axil_rready(1'b1),
        .m_axil_awaddr(), .m_axil_awvalid(m_awv), .m_axil_awready(1'b1), .m_axil_wdata(), .m_axil_wstrb(),
        .m_axil_wvalid(m_wv), .m_axil_wready(1'b1), .m_axil_bresp(2'b0), .m_axil_bvalid(mbv), .m_axil_bready(mbr),
        .m_axil_araddr(), .m_axil_arvalid(m_arv), .m_axil_arready(1'b1), .m_axil_rdata(32'h55), .m_axil_rresp(2'b0),
        .m_axil_rvalid(mrv), .m_axil_rready(mrr),
        .link_tx_clk(ba_clk), .link_tx_data(ba_d), .link_tx_frame(ba_f), .rclk(ab_rclk),
        .link_rx_data(ab_rd), .link_rx_frame(ab_rf), .stat_crc_errors(), .stat_timeouts());
    always @(posedge clkb) begin
        if (m_awv && m_wv) mbv <= 1; else if (mbr) mbv <= 0;
        if (m_arv) mrv <= 1; else if (mrr) mrv <= 0;
    end
    integer wl, rl;
    initial begin
        done = 0; wait (start);
        repeat (5) @(posedge clk); aresetn = 1; repeat (20) @(posedge clk);
        @(negedge clk) awv = 1; @(negedge clk) awv = 0;
        wl = 0; while (!bv) begin @(negedge clk); wl = wl + 1; end
        repeat (10) @(negedge clk);
        arv = 1; @(negedge clk) arv = 0;
        rl = 0; while (!rv) begin @(negedge clk); rl = rl + 1; end
        $display("LANES %0d: write %0d clocks, read %0d clocks", LANES, wl, rl);
        done = 1;
    end
endmodule

module tb_d2d_perf;
    wire d8, d16, d32;
    d2d_perf_pair #(.LANES(32)) p32 (.start(1'b1), .done(d32));
    d2d_perf_pair #(.LANES(16)) p16 (.start(d32), .done(d16));
    d2d_perf_pair #(.LANES(8))  p8  (.start(d16), .done(d8));
    initial begin wait (d8); $display("TEST PASSED"); $finish; end
    initial begin #100000 $display("TIMEOUT TEST FAILED"); $finish; end
endmodule
