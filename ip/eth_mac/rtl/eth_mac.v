// -----------------------------------------------------------------------------
// eth_mac : 10/100/1000 Mbit/s full-duplex Ethernet MAC.
//
//  Transmit side runs on clk, receive side on rclk (the PHY receive clock).
//  cfg_mii = 0: GMII, both clocks 125 MHz.
//  cfg_mii = 1: MII on txd[3:0] / rxd[3:0], clocks 25 MHz (100 M) or 2.5 MHz (10 M),
//  both supplied by the PHY. Selecting and forwarding the transmit clock is done
//  outside the core (see the user guide).
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module eth_mac #(
    parameter TARGET = "FPGA",
    parameter MAX_FRAME = 1522
) (
    input  wire       clk,
    input  wire       rst,
    input  wire       rclk,
    input  wire       rrst,
    input  wire       cfg_mii,

    input  wire [7:0] s_tdata,
    input  wire       s_tvalid,
    output wire       s_tready,
    input  wire       s_tlast,
    input  wire       s_tuser,

    output wire [7:0] m_tdata,
    output wire       m_tvalid,
    output wire       m_tlast,
    output wire       m_tuser,

    output wire [7:0] gmii_txd,
    output wire       gmii_tx_en,
    output wire       gmii_tx_er,
    input  wire [7:0] gmii_rxd,
    input  wire       gmii_rx_dv,
    input  wire       gmii_rx_er,

    output wire       tx_underrun,

    output wire        rx_st_valid,
    output wire [3:0]  rx_st_code,
    output wire [15:0] rx_st_len,
    output wire [7:0]  rx_st_preamble,
    output wire [15:0] rx_st_gap
);
    // cfg_mii is static; one synchroniser per clock domain
    (* ASYNC_REG = "TRUE" *) reg [1:0] mii_tx, mii_rx;
    always @(posedge clk)  mii_tx <= {mii_tx[0], cfg_mii};
    always @(posedge rclk) mii_rx <= {mii_rx[0], cfg_mii};

    eth_mac_tx #(.TARGET(TARGET)) u_tx (
        .clk(clk), .rst(rst), .cfg_mii(mii_tx[1]),
        .s_tdata(s_tdata), .s_tvalid(s_tvalid), .s_tready(s_tready), .s_tlast(s_tlast), .s_tuser(s_tuser),
        .gmii_txd(gmii_txd), .gmii_tx_en(gmii_tx_en), .gmii_tx_er(gmii_tx_er), .underrun(tx_underrun));

    eth_mac_rx #(.TARGET(TARGET), .MAX_FRAME(MAX_FRAME)) u_rx (
        .rclk(rclk), .rrst(rrst), .cfg_mii(mii_rx[1]),
        .gmii_rxd(gmii_rxd), .gmii_rx_dv(gmii_rx_dv), .gmii_rx_er(gmii_rx_er),
        .m_tdata(m_tdata), .m_tvalid(m_tvalid), .m_tlast(m_tlast), .m_tuser(m_tuser),
        .st_valid(rx_st_valid), .st_code(rx_st_code), .st_len(rx_st_len), .st_preamble(rx_st_preamble),
        .st_gap(rx_st_gap));
endmodule
