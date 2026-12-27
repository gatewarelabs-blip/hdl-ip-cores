`timescale 1ns/1ps
// End to end: two nodes (udp_ip + eth_mac) joined by GMII. A sends datagrams to B
// and B echoes them; ARP resolves by itself. Payload is compared at A.
module tb_udp_mac;
    reg clk = 0, rst = 1;
    always #4 clk = ~clk;

    wire [7:0] ab, ba;
    wire       ab_en, ab_er, ba_en, ba_er;

    reg  [7:0]  a_sd = 0;
    reg         a_sv = 0, a_sl = 0;
    reg  [15:0] a_len = 0;
    wire        a_sr;
    wire [7:0]  a_md, b_md;
    wire        a_mv, a_ml, a_mu, b_mv, b_ml, b_mu;
    wire [31:0] b_ip;
    wire [15:0] b_sp, b_dp, b_len;

    // B echo buffer: one datagram
    reg [7:0]  buf_ [0:2047];
    integer    wp = 0, rp = 0, elen = 0;
    reg        echo = 0;
    wire       b_sr;
    wire [7:0] b_sd = buf_[rp];
    wire       b_sl = rp == elen - 1;
    always @(posedge clk) begin
        if (b_mv) begin buf_[wp] <= b_md; wp <= b_ml ? 0 : wp + 1; if (b_ml) begin elen <= wp + 1; echo <= 1; rp <= 0; end end
        if (echo && b_sr) begin rp <= rp + 1; if (b_sl) echo <= 0; end
    end

`define NODE(NAME, MAC, IP, TXD, TXEN, TXER, RXD, RXDV, RXER) \
    wire [7:0] NAME``_td, NAME``_rd; wire NAME``_tv, NAME``_tr, NAME``_tl, NAME``_tu, NAME``_rv, NAME``_rl, NAME``_ru; \
    eth_mac NAME``_mac (.clk(clk), .rst(rst), .rclk(clk), .rrst(rst), .cfg_mii(1'b0), \
        .s_tdata(NAME``_td), .s_tvalid(NAME``_tv), .s_tready(NAME``_tr), .s_tlast(NAME``_tl), .s_tuser(NAME``_tu), \
        .m_tdata(NAME``_rd), .m_tvalid(NAME``_rv), .m_tlast(NAME``_rl), .m_tuser(NAME``_ru), \
        .gmii_txd(TXD), .gmii_tx_en(TXEN), .gmii_tx_er(TXER), .gmii_rxd(RXD), .gmii_rx_dv(RXDV), .gmii_rx_er(RXER), .tx_underrun());

    `NODE(a, 48'h02000000AA01, 32'hC0A8010A, ab, ab_en, ab_er, ba, ba_en, ba_er)
    `NODE(b, 48'h02000000BB02, 32'hC0A80114, ba, ba_en, ba_er, ab, ab_en, ab_er)

    udp_ip a_ip (.clk(clk), .rst(rst), .local_mac(48'h02000000AA01), .local_ip(32'hC0A8010A),
        .rx_tdata(a_rd), .rx_tvalid(a_rv), .rx_tlast(a_rl), .rx_tuser(a_ru),
        .tx_tdata(a_td), .tx_tvalid(a_tv), .tx_tready(a_tr), .tx_tlast(a_tl), .tx_tuser(a_tu),
        .s_udp_tdata(a_sd), .s_udp_tvalid(a_sv), .s_udp_tready(a_sr), .s_udp_tlast(a_sl),
        .s_udp_dst_ip(32'hC0A80114), .s_udp_src_port(16'd1111), .s_udp_dst_port(16'd2222), .s_udp_len(a_len),
        .udp_tx_drop(), .m_udp_tdata(a_md), .m_udp_tvalid(a_mv), .m_udp_tlast(a_ml), .m_udp_tuser(a_mu),
        .m_udp_src_ip(), .m_udp_src_port(), .m_udp_dst_port(), .m_udp_len());

    udp_ip b_ipc (.clk(clk), .rst(rst), .local_mac(48'h02000000BB02), .local_ip(32'hC0A80114),
        .rx_tdata(b_rd), .rx_tvalid(b_rv), .rx_tlast(b_rl), .rx_tuser(b_ru),
        .tx_tdata(b_td), .tx_tvalid(b_tv), .tx_tready(b_tr), .tx_tlast(b_tl), .tx_tuser(b_tu),
        .s_udp_tdata(b_sd), .s_udp_tvalid(echo), .s_udp_tready(b_sr), .s_udp_tlast(b_sl),
        .s_udp_dst_ip(b_ip), .s_udp_src_port(b_dp), .s_udp_dst_port(b_sp), .s_udp_len(b_len),
        .udp_tx_drop(), .m_udp_tdata(b_md), .m_udp_tvalid(b_mv), .m_udp_tlast(b_ml), .m_udp_tuser(b_mu),
        .m_udp_src_ip(b_ip), .m_udp_src_port(b_sp), .m_udp_dst_port(b_dp), .m_udp_len(b_len));

    integer errors = 0, got = 0, n = 0, cur = 0, k, i, L;
    function [7:0] pat(input integer f, input integer j); pat = f * 31 + j * 7 + (j >> 8); endfunction
    always @(posedge clk) if (a_mv) begin
        if (a_md !== pat(cur, n)) errors = errors + 1;
        n = n + 1;
        if (a_ml) begin if (a_mu || n != a_len) errors = errors + 1; got = got + 1; n = 0; end
    end

    initial begin
        repeat (8) @(negedge clk); rst = 0; repeat (8) @(negedge clk);
        for (k = 0; k < 6; k = k + 1) begin
            cur = k;
            L = (k == 0) ? 1 : (k == 1) ? 10 : (k == 2) ? 64 : (k == 3) ? 500 : (k == 4) ? 1471 : 1472;
            a_len = L; i = 0;
            while (i < L) begin
                @(negedge clk); a_sv = 1; a_sd = pat(k, i); a_sl = (i == L - 1);
                #1; if (a_sr) i = i + 1;
                @(posedge clk);
            end
            @(negedge clk); a_sv = 0; a_sl = 0;
            wait (got == k + 1); repeat (50) @(negedge clk);
        end
        if (errors == 0) $display("TEST PASSED (udp_ip + eth_mac: ARP and %0d echoed datagrams over GMII)", got);
        else $display("TEST FAILED (%0d errors)", errors);
        $finish;
    end
    initial begin #2000000; $display("TIMEOUT (got %0d)", got); $finish; end
endmodule
