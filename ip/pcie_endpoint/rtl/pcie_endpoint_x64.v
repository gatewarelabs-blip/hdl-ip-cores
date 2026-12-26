// -----------------------------------------------------------------------------
// pcie_endpoint_x64 (BASIC) : pcie_endpoint behind 64-bit TLP streams.
// The core stays 32 bits wide; the adapters only change the interface width.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module pcie_endpoint_x64 #(
    parameter TARGET = "FPGA",
    parameter BAR_AW    = 16,
    parameter MPS_BYTES = 128
) (
    input  wire              clk,
    input  wire              rstn,
    input  wire [15:0]       cfg_completer_id,   // {bus, device, function} from the hard block

    // TLPs received from the link (64-bit)
    input  wire [63:0]       rx_tdata,
    input  wire [7:0]        rx_tkeep,
    input  wire              rx_tvalid,
    input  wire              rx_tlast,
    output wire              rx_tready,

    // TLPs to transmit (64-bit)
    output wire [63:0]       tx_tdata,
    output wire [7:0]        tx_tkeep,
    output wire              tx_tvalid,
    output wire              tx_tlast,
    input  wire              tx_tready,

    // AXI4-Lite master
    output wire [BAR_AW-1:0] m_axil_awaddr,
    output wire              m_axil_awvalid,
    input  wire              m_axil_awready,
    output wire [31:0]       m_axil_wdata,
    output wire [3:0]        m_axil_wstrb,
    output wire              m_axil_wvalid,
    input  wire              m_axil_wready,
    input  wire [1:0]        m_axil_bresp,
    input  wire              m_axil_bvalid,
    output wire              m_axil_bready,
    output wire [BAR_AW-1:0] m_axil_araddr,
    output wire              m_axil_arvalid,
    input  wire              m_axil_arready,
    input  wire [31:0]       m_axil_rdata,
    input  wire [1:0]        m_axil_rresp,
    input  wire              m_axil_rvalid,
    output wire              m_axil_rready,

    // one-clock event pulses
    output wire              err_unsupported,     // unsupported request received
    output wire              err_malformed,       // malformed TLP dropped
    output wire              err_poisoned,        // poisoned write dropped
    output wire              err_unexpected_cpl,  // completion received (this target issues no requests)
    output wire              err_axi              // AXI4-Lite error response
);
    wire [31:0] d_rxdata, d_txdata;
    wire        d_rxvalid, d_rxlast, d_rxready, d_txvalid, d_txlast, d_txready;

    pcie_axis_64to32 #(.TARGET(TARGET)) u_rx (
        .clk(clk), .rstn(rstn),
        .s_tdata(rx_tdata), .s_tkeep(rx_tkeep), .s_tvalid(rx_tvalid), .s_tlast(rx_tlast), .s_tready(rx_tready),
        .m_tdata(d_rxdata), .m_tvalid(d_rxvalid), .m_tlast(d_rxlast), .m_tready(d_rxready));

    pcie_endpoint #(.TARGET(TARGET), .BAR_AW(BAR_AW), .MPS_BYTES(MPS_BYTES)) u_core (
        .clk(clk),
        .rstn(rstn),
        .cfg_completer_id(cfg_completer_id),
        .rx_tdata(d_rxdata),
        .rx_tvalid(d_rxvalid),
        .rx_tlast(d_rxlast),
        .rx_tready(d_rxready),
        .tx_tdata(d_txdata),
        .tx_tvalid(d_txvalid),
        .tx_tlast(d_txlast),
        .tx_tready(d_txready),
        .m_axil_awaddr(m_axil_awaddr),
        .m_axil_awvalid(m_axil_awvalid),
        .m_axil_awready(m_axil_awready),
        .m_axil_wdata(m_axil_wdata),
        .m_axil_wstrb(m_axil_wstrb),
        .m_axil_wvalid(m_axil_wvalid),
        .m_axil_wready(m_axil_wready),
        .m_axil_bresp(m_axil_bresp),
        .m_axil_bvalid(m_axil_bvalid),
        .m_axil_bready(m_axil_bready),
        .m_axil_araddr(m_axil_araddr),
        .m_axil_arvalid(m_axil_arvalid),
        .m_axil_arready(m_axil_arready),
        .m_axil_rdata(m_axil_rdata),
        .m_axil_rresp(m_axil_rresp),
        .m_axil_rvalid(m_axil_rvalid),
        .m_axil_rready(m_axil_rready),
        .err_unsupported(err_unsupported),
        .err_malformed(err_malformed),
        .err_poisoned(err_poisoned),
        .err_unexpected_cpl(err_unexpected_cpl),
        .err_axi(err_axi));

    pcie_axis_32to64 #(.TARGET(TARGET)) u_tx (
        .clk(clk), .rstn(rstn),
        .s_tdata(d_txdata), .s_tvalid(d_txvalid), .s_tlast(d_txlast), .s_tready(d_txready),
        .m_tdata(tx_tdata), .m_tkeep(tx_tkeep), .m_tvalid(tx_tvalid), .m_tlast(tx_tlast), .m_tready(tx_tready));
endmodule
