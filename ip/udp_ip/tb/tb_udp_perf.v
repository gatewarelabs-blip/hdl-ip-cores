`timescale 1ns/1ps
// End to end and performance: node A (udp_ip + eth_mac) sends back-to-back datagrams
// to node B over GMII at 125 MHz. Checks the payload, measures the frame period on
// the wire and the latency through both stacks.
module tb_udp_perf;
    reg clk = 0, rst = 1;
    always #4 clk = ~clk;
    localparam [15:0] L = 16'd1472;
    localparam N = 20;

    wire [7:0] ab, ba;
    wire       ab_en, ab_er, ba_en, ba_er;
    reg  [7:0] sd = 0;
    reg        sv = 0, sl = 0;
    wire       sr, mv, ml, mu;
    wire [7:0] md;

    wire [7:0] a_td, a_rd;
    wire       a_tv, a_tr, a_tl, a_tu, a_rv, a_rl, a_ru;
    eth_mac a_mac (.clk(clk), .rst(rst), .rclk(clk), .rrst(rst), .cfg_mii(1'b0),
        .s_tdata(a_td), .s_tvalid(a_tv), .s_tready(a_tr), .s_tlast(a_tl), .s_tuser(a_tu),
        .m_tdata(a_rd), .m_tvalid(a_rv), .m_tlast(a_rl), .m_tuser(a_ru),
        .gmii_txd(ab), .gmii_tx_en(ab_en), .gmii_tx_er(ab_er),
        .gmii_rxd(ba), .gmii_rx_dv(ba_en), .gmii_rx_er(ba_er), .tx_underrun());

    wire [7:0] b_td, b_rd;
    wire       b_tv, b_tr, b_tl, b_tu, b_rv, b_rl, b_ru;
    eth_mac b_mac (.clk(clk), .rst(rst), .rclk(clk), .rrst(rst), .cfg_mii(1'b0),
        .s_tdata(b_td), .s_tvalid(b_tv), .s_tready(b_tr), .s_tlast(b_tl), .s_tuser(b_tu),
        .m_tdata(b_rd), .m_tvalid(b_rv), .m_tlast(b_rl), .m_tuser(b_ru),
        .gmii_txd(ba), .gmii_tx_en(ba_en), .gmii_tx_er(ba_er),
        .gmii_rxd(ab), .gmii_rx_dv(ab_en), .gmii_rx_er(ab_er), .tx_underrun());

    udp_ip a_ip (.clk(clk), .rst(rst), .local_mac(48'h02000000AA01), .local_ip(32'hC0A8010A),
        .rx_tdata(a_rd), .rx_tvalid(a_rv), .rx_tlast(a_rl), .rx_tuser(a_ru),
        .tx_tdata(a_td), .tx_tvalid(a_tv), .tx_tready(a_tr), .tx_tlast(a_tl), .tx_tuser(a_tu),
        .s_udp_tdata(sd), .s_udp_tvalid(sv), .s_udp_tready(sr), .s_udp_tlast(sl),
        .s_udp_dst_ip(32'hC0A80114), .s_udp_src_port(16'd1111), .s_udp_dst_port(16'd2222), .s_udp_len(L), .udp_tx_drop(),
        .m_udp_tdata(), .m_udp_tvalid(), .m_udp_tlast(), .m_udp_tuser(), .m_udp_src_ip(),
        .m_udp_src_port(), .m_udp_dst_port(), .m_udp_len());

    udp_ip b_ip (.clk(clk), .rst(rst), .local_mac(48'h02000000BB02), .local_ip(32'hC0A80114),
        .rx_tdata(b_rd), .rx_tvalid(b_rv), .rx_tlast(b_rl), .rx_tuser(b_ru),
        .tx_tdata(b_td), .tx_tvalid(b_tv), .tx_tready(b_tr), .tx_tlast(b_tl), .tx_tuser(b_tu),
        .s_udp_tdata(8'd0), .s_udp_tvalid(1'b0), .s_udp_tready(), .s_udp_tlast(1'b0),
        .s_udp_dst_ip(32'd0), .s_udp_src_port(16'd0), .s_udp_dst_port(16'd0), .s_udp_len(16'd0), .udp_tx_drop(),
        .m_udp_tdata(md), .m_udp_tvalid(mv), .m_udp_tlast(ml), .m_udp_tuser(mu), .m_udp_src_ip(),
        .m_udp_src_port(), .m_udp_dst_port(), .m_udp_len());

    function [7:0] pat(input integer f, input integer j); pat = f * 31 + j * 7 + (j >> 8); endfunction

    integer errors = 0, got = 0, n = 0, cyc = 0, frames = 0, first_cyc = 0, last_cyc = 0;
    integer app_cyc = -1, wire_cyc = -1, rxfirst = -1, out_cyc = -1;
    reg en_d = 0;
    always @(posedge clk) begin
        cyc = cyc + 1;
        if (ab_en && !en_d && got >= 1) begin
            if (frames == 0) first_cyc = cyc;
            last_cyc = cyc; frames = frames + 1;
        end
        en_d = ab_en;
        if (mv) begin
            if (md !== pat(got, n)) errors = errors + 1;
            n = n + 1;
            if (ml) begin if (mu || n != L) errors = errors + 1; got = got + 1; n = 0; end
        end
    end

    task datagram(input integer k);
        integer i;
        begin
            i = 0;
            while (i < L) begin
                @(negedge clk); sv = 1; sd = pat(k, i); sl = (i == L - 1);
                #1; if (sr) i = i + 1;
            end
        end
    endtask

    integer k, t_app, t_wire, t_out;
    initial begin
        repeat (8) @(negedge clk); rst = 0; repeat (8) @(negedge clk);
        datagram(0);                                    // resolves ARP
        @(negedge clk); sv = 0; wait (got == 1); repeat (100) @(negedge clk);
        // latency, with the address already known
        fork
            begin datagram(1); @(negedge clk); sv = 0; end
            begin
                wait (sv); t_app = cyc;
                wait (ab_en); t_wire = cyc;
                wait (mv); t_out = cyc;
            end
        join
        for (k = 2; k <= N; k = k + 1) datagram(k);
        @(negedge clk); sv = 0; sl = 0;
        wait (got == N + 1); repeat (50) @(negedge clk);
        $display("PERF first app byte to first GMII byte: %0d clocks", t_wire - t_app);
        $display("PERF first app byte to first byte delivered at B: %0d clocks", t_out - t_app);
        $display("PERF frame period: %0d clocks for %0d payload bytes", (last_cyc - first_cyc) / (frames - 1), L);
        $display("PERF UDP payload rate at 125 MHz: %0.1f Mbit/s", 1000.0 * L * (frames - 1) / (last_cyc - first_cyc));
        if (errors == 0) $display("TEST PASSED (udp_ip + eth_mac: %0d datagrams over GMII)", got);
        else $display("TEST FAILED (%0d errors)", errors);
        $finish;
    end
    initial begin #3000000; $display("TIMEOUT (got %0d)", got); $finish; end
endmodule
