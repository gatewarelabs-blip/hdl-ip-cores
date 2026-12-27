// -----------------------------------------------------------------------------
// udp_ip : UDP/IPv4 with ARP and ping (ICMP echo), on 8-bit AXI4-Stream frames.
//
//  Connect rx_* / tx_* to eth_mac (or any MAC that delivers frames without
//  preamble and FCS). One clock for everything: if the MAC receive clock differs,
//  put an asynchronous FIFO between the MAC and rx_*.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module udp_ip #(
    parameter TARGET = "FPGA",
    parameter PING_AW = 11,
    parameter ARP_TIMEOUT = 125000000,
    parameter ARP_TRIES = 3,
    parameter ARP_STRICT = 1
) (
    input  wire        clk,
    input  wire        rst,
    input  wire [47:0] local_mac,
    input  wire [31:0] local_ip,

    input  wire [7:0]  rx_tdata,
    input  wire        rx_tvalid,
    input  wire        rx_tlast,
    input  wire        rx_tuser,

    output wire [7:0]  tx_tdata,
    output wire        tx_tvalid,
    input  wire        tx_tready,
    output wire        tx_tlast,
    output wire        tx_tuser,

    input  wire [7:0]  s_udp_tdata,
    input  wire        s_udp_tvalid,
    output wire        s_udp_tready,
    input  wire        s_udp_tlast,
    input  wire [31:0] s_udp_dst_ip,
    input  wire [15:0] s_udp_src_port,
    input  wire [15:0] s_udp_dst_port,
    input  wire [15:0] s_udp_len,
    output wire        udp_tx_drop,

    output wire [7:0]  m_udp_tdata,
    output wire        m_udp_tvalid,
    output wire        m_udp_tlast,
    output wire        m_udp_tuser,
    output wire [31:0] m_udp_src_ip,
    output wire [15:0] m_udp_src_port,
    output wire [15:0] m_udp_dst_port,
    output wire [15:0] m_udp_len,

    output wire        rx_st_valid,
    output wire [3:0]  rx_st_code,
    output wire        ip_conflict,
    output wire        arp_rejected
);
    wire        arp_valid, arp_is_req, ping_valid, ping_done;
    wire [47:0] arp_sha, ping_mac;
    wire [31:0] arp_spa, ping_ip;
    wire [15:0] ping_len;
    wire [PING_AW-1:0] ping_raddr;
    wire [7:0]  ping_rdata;

    udp_ip_rx #(.TARGET(TARGET), .PING_AW(PING_AW)) u_rx (
        .clk(clk), .rst(rst), .local_mac(local_mac), .local_ip(local_ip),
        .rx_tdata(rx_tdata), .rx_tvalid(rx_tvalid), .rx_tlast(rx_tlast), .rx_tuser(rx_tuser),
        .m_udp_tdata(m_udp_tdata), .m_udp_tvalid(m_udp_tvalid), .m_udp_tlast(m_udp_tlast),
        .m_udp_tuser(m_udp_tuser), .m_udp_src_ip(m_udp_src_ip), .m_udp_src_port(m_udp_src_port),
        .m_udp_dst_port(m_udp_dst_port), .m_udp_len(m_udp_len),
        .st_valid(rx_st_valid), .st_code(rx_st_code), .ip_conflict(ip_conflict),
        .arp_valid(arp_valid), .arp_is_req(arp_is_req), .arp_sha(arp_sha), .arp_spa(arp_spa),
        .ping_valid(ping_valid), .ping_done(ping_done), .ping_mac(ping_mac), .ping_ip(ping_ip),
        .ping_len(ping_len), .ping_raddr(ping_raddr), .ping_rdata(ping_rdata));

    udp_ip_tx #(.TARGET(TARGET), .PING_AW(PING_AW), .ARP_TIMEOUT(ARP_TIMEOUT), .ARP_TRIES(ARP_TRIES),
                .ARP_STRICT(ARP_STRICT)) u_tx (
        .clk(clk), .rst(rst), .local_mac(local_mac), .local_ip(local_ip),
        .s_udp_tdata(s_udp_tdata), .s_udp_tvalid(s_udp_tvalid), .s_udp_tready(s_udp_tready),
        .s_udp_tlast(s_udp_tlast), .s_udp_dst_ip(s_udp_dst_ip), .s_udp_src_port(s_udp_src_port),
        .s_udp_dst_port(s_udp_dst_port), .s_udp_len(s_udp_len), .udp_tx_drop(udp_tx_drop),
        .tx_tdata(tx_tdata), .tx_tvalid(tx_tvalid), .tx_tready(tx_tready), .tx_tlast(tx_tlast), .tx_tuser(tx_tuser),
        .arp_rejected(arp_rejected), .arp_valid(arp_valid), .arp_is_req(arp_is_req), .arp_sha(arp_sha), .arp_spa(arp_spa),
        .ping_valid(ping_valid), .ping_done(ping_done), .ping_mac(ping_mac), .ping_ip(ping_ip),
        .ping_len(ping_len), .ping_raddr(ping_raddr), .ping_rdata(ping_rdata));
endmodule
