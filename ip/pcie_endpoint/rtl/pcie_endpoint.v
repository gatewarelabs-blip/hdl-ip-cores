// -----------------------------------------------------------------------------
// pcie_endpoint (BASIC) : PCI Express transaction-layer TARGET.
//
//  This is NOT a PCIe controller: there is no PHY, no data link layer and no
//  configuration space here. It sits behind a PCIe hard block (or any soft
//  controller) that delivers and accepts Transaction Layer Packets (TLPs) on a
//  32-bit AXI4-Stream style interface.
//
//  Stream format: one DW per beat, tlast on the last DW of a TLP.
//   * header DWs use the bit order of the PCIe specification
//     (bits [31:29] of the first DW are Fmt[2:0]);
//   * payload DWs are little endian (bits [7:0] = lowest byte address).
//
//  * Memory Write  -> AXI4-Lite writes (byte enables become WSTRB)
//  * Memory Read   -> AXI4-Lite reads, answered with Completions split at
//                     MPS_BYTES-aligned addresses
//  * Other non-posted requests -> Completion with status Unsupported Request
//  * AXI read error            -> Completion with status Completer Abort
//  * Malformed / poisoned / unexpected TLPs are dropped and flagged
//
//  One TLP is processed at a time, in arrival order. The whole TLP is received
//  and checked before anything is written.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module pcie_endpoint #(
    parameter TARGET = "FPGA",
    parameter BAR_AW    = 16,                 // size of the BAR window = 2^BAR_AW bytes (12..32)
    parameter MPS_BYTES = 128                 // Max_Payload_Size: 128, 256, 512, 1024, 2048 or 4096
) (
    input  wire              clk,
    input  wire              rstn,
    input  wire [15:0]       cfg_completer_id,   // {bus, device, function} from the hard block

    // TLPs received from the link
    input  wire [31:0]       rx_tdata,
    input  wire              rx_tvalid,
    input  wire              rx_tlast,
    output wire              rx_tready,

    // TLPs to transmit (completions)
    output reg  [31:0]       tx_tdata,
    output wire              tx_tvalid,
    output wire              tx_tlast,
    input  wire              tx_tready,

    // AXI4-Lite master
    output wire [BAR_AW-1:0] m_axil_awaddr,
    output reg               m_axil_awvalid,
    input  wire              m_axil_awready,
    output reg  [31:0]       m_axil_wdata,
    output reg  [3:0]        m_axil_wstrb,
    output reg               m_axil_wvalid,
    input  wire              m_axil_wready,
    input  wire [1:0]        m_axil_bresp,
    input  wire              m_axil_bvalid,
    output wire              m_axil_bready,
    output wire [BAR_AW-1:0] m_axil_araddr,
    output reg               m_axil_arvalid,
    input  wire              m_axil_arready,
    input  wire [31:0]       m_axil_rdata,
    input  wire [1:0]        m_axil_rresp,
    input  wire              m_axil_rvalid,
    output wire              m_axil_rready,

    // one-clock event pulses
    output reg               err_unsupported,     // unsupported request received
    output reg               err_malformed,       // malformed TLP dropped
    output reg               err_poisoned,        // poisoned write dropped
    output reg               err_unexpected_cpl,  // completion received (this target issues no requests)
    output reg               err_axi              // AXI4-Lite error response
);
    localparam MPS_DW = MPS_BYTES / 4;
    localparam PW     = $clog2(MPS_DW);

    localparam [3:0] S_RX = 4'd0, S_CHECK = 4'd1, S_DECODE = 4'd2, S_WSTART = 4'd3, S_WWAIT = 4'd4,
                     S_RSETUP = 4'd5, S_RSTART = 4'd6, S_RWAIT = 4'd7, S_H0 = 4'd8, S_H1 = 4'd9,
                     S_H2 = 4'd10, S_DATA = 4'd11, S_NEXT = 4'd12;
    reg [3:0] st;

    // ---------------- receive: header registers and payload buffer ----------------
    reg [31:0] h0, h1, h2, h3;
    reg [10:0] rxn;                            // DWs received (saturates)
    reg [31:0] buffer [0:MPS_DW-1];

    wire [2:0] fmt    = h0[31:29];
    wire [4:0] typ    = h0[28:24];
    wire       is4    = fmt[0];
    wire       hasd   = fmt[1];
    wire       td     = h0[15];
    wire       ep     = h0[14];
    wire [10:0] len   = (h0[9:0] == 10'd0) ? 11'd1024 : {1'b0, h0[9:0]};
    wire [3:0] fbe    = h1[3:0];
    wire [3:0] lbe    = h1[7:4];
    wire [31:0] addr  = is4 ? h3 : h2;         // low 32 address bits

    wire is_mem    = (typ == 5'b00000);
    wire is_mrd    = is_mem && !hasd;
    wire is_mwr    = is_mem &&  hasd;
    wire is_mrdlk  = (typ == 5'b00001) && !hasd;
    wire is_io     = (typ == 5'b00010) && !is4;
    wire is_cfg    = (typ[4:1] == 4'b0010) && !is4;
    wire is_atomic = ((typ == 5'b01100) || (typ == 5'b01101) || (typ == 5'b01110)) && hasd;
    wire is_cpl    = (typ[4:1] == 4'b0101) && !is4;
    wire is_msg    = (typ[4:3] == 2'b10) && is4;
    wire known     = !fmt[2] && (is_mem || is_mrdlk || is_io || is_cfg || is_atomic || is_cpl || is_msg);

    // header position of the incoming DW
    wire       hdr4    = (rxn == 11'd0) ? rx_tdata[29] : is4;
    wire [10:0] hlen   = hdr4 ? 11'd4 : 11'd3;
    wire       in_hdr  = (rxn < hlen);
    wire [10:0] didx   = rxn - hlen;

    assign rx_tready = (st == S_RX);

    // ---------------- length / format checks (registered to ease timing) ----------------
    reg [10:0] exp_total;
    reg        bad_be, bad_4k, bad_mps;
    wire       addr_req = is_mem || is_mrdlk || is_atomic;
    always @(posedge clk) begin
        exp_total <= (is4 ? 11'd4 : 11'd3) + (hasd ? len : 11'd0) + {10'd0, td};
        bad_be    <= (is_mem || is_mrdlk) && ((len == 11'd1) ? (lbe != 4'd0) : ((fbe == 4'd0) || (lbe == 4'd0)));
        bad_4k    <= addr_req && (({2'b00, addr[11:2]} + {1'b0, len}) > 12'd1024);
        bad_mps   <= hasd && (len > MPS_DW);
    end

    // ---------------- byte count and lower address of a read ----------------
    function [1:0] first_off(input [3:0] be);
        first_off = be[0] ? 2'd0 : be[1] ? 2'd1 : be[2] ? 2'd2 : be[3] ? 2'd3 : 2'd0;
    endfunction
    function [1:0] last_gap(input [3:0] be);     // disabled bytes at the top of a DW
        last_gap = be[3] ? 2'd0 : be[2] ? 2'd1 : be[1] ? 2'd2 : be[0] ? 2'd3 : 2'd0;
    endfunction
    wire [3:0]  end_be   = (len == 11'd1) ? fbe : lbe;
    wire [12:0] read_bc  = (len == 11'd1 && fbe == 4'd0) ? 13'd1
                         : {len, 2'b00} - {11'd0, first_off(fbe)} - {11'd0, last_gap(end_be)};

    // ---------------- execution ----------------
    reg [BAR_AW-3:0] dwa;                       // current DW address inside the BAR
    reg [BAR_AW-3:0] cstart;                    // first DW address of the current completion
    reg [10:0]       rem;                       // DWs still to do
    reg [10:0]       chunk;                     // DWs in the current completion
    reg [PW-1:0]     idx;                       // buffer index
    reg [12:0]       bc;                        // byte count still to return
    reg [1:0]        off;                       // byte offset of the first returned byte
    reg [2:0]        status;                    // completion status
    reg              first;                     // first DW of a write
    reg              zero_len;                  // zero-length read
    reg              is_lk;

    wire [31:0] dwa_ext   = {{(34-BAR_AW){1'b0}}, dwa};
    wire [31:0] cst_ext   = {{(34-BAR_AW){1'b0}}, cstart};
    wire [10:0] to_bound  = MPS_DW - {{(11-PW){1'b0}}, dwa_ext[PW-1:0]};
    wire        last_data = ({{(11-PW){1'b0}}, idx} == chunk - 11'd1);
    wire [31:0] byte_addr = {dwa_ext[29:0], 2'b00};

    assign m_axil_awaddr = byte_addr[BAR_AW-1:0];
    assign m_axil_araddr = byte_addr[BAR_AW-1:0];
    assign m_axil_bready = (st == S_WWAIT) && !m_axil_awvalid && !m_axil_wvalid;
    assign m_axil_rready = (st == S_RWAIT) && !m_axil_arvalid;

    wire cpl_data = (status == 3'b000);
    assign tx_tvalid = (st == S_H0) || (st == S_H1) || (st == S_H2) || (st == S_DATA);
    assign tx_tlast  = (st == S_DATA && last_data) || (st == S_H2 && !cpl_data);
    always @* begin
        case (st)
            // Fmt/Type, T9, TC, T8, Attr[2], Attr[1:0], Length
            S_H0:    tx_tdata = {1'b0, cpl_data, 1'b0, 4'b0101, is_lk, h0[23:18], 4'b0000, h0[13:12], 2'b00,
                                 cpl_data ? chunk[9:0] : 10'd0};
            S_H1:    tx_tdata = {cfg_completer_id, status, 1'b0, bc[11:0]};
            S_H2:    tx_tdata = {h1[31:16], h1[15:8], 1'b0, is_mem || is_mrdlk ? {cst_ext[4:0], off} : 7'd0};
            default: tx_tdata = buffer[idx];
        endcase
    end

    wire [3:0] wbe = first ? fbe : (rem == 11'd1) ? lbe : 4'hF;

    always @(posedge clk) begin
        err_unsupported <= 1'b0; err_malformed <= 1'b0; err_poisoned <= 1'b0;
        err_unexpected_cpl <= 1'b0; err_axi <= 1'b0;
        if (!rstn) begin
            st <= S_RX; rxn <= 0;
            m_axil_awvalid <= 1'b0; m_axil_wvalid <= 1'b0; m_axil_arvalid <= 1'b0;
            m_axil_wdata <= 0; m_axil_wstrb <= 0;
            h0 <= 0; h1 <= 0; h2 <= 0; h3 <= 0;
            dwa <= 0; cstart <= 0; rem <= 0; chunk <= 0; idx <= 0; bc <= 0; off <= 0; status <= 0;
            first <= 0; zero_len <= 0; is_lk <= 0;
        end else begin
            case (st)
                S_RX: if (rx_tvalid) begin
                    if (rxn == 11'd0) h0 <= rx_tdata;
                    if (rxn == 11'd1) h1 <= rx_tdata;
                    if (rxn == 11'd2) h2 <= rx_tdata;
                    if (rxn == 11'd3 && is4) h3 <= rx_tdata;
                    if (rxn != 11'h7FF) rxn <= rxn + 11'd1;
                    if (rx_tlast) st <= S_CHECK;
                end
                S_CHECK: st <= S_DECODE;       // exp_total / bad_* settle
                S_DECODE: begin
                    rxn <= 0; idx <= 0; st <= S_RX;
                    if (rxn < 11'd3 || !known || rxn != exp_total || bad_be || bad_4k || (is_mwr && bad_mps)) begin
                        err_malformed <= 1'b1;
                    end else if (is_cpl) begin
                        err_unexpected_cpl <= 1'b1;
                    end else if (is_msg) begin
                        err_unsupported <= 1'b1;               // posted: no completion
                    end else if (is_mwr) begin
                        if (ep) err_poisoned <= 1'b1;
                        else begin
                            dwa <= addr[BAR_AW-1:2]; rem <= len; first <= 1'b1; st <= S_WSTART;
                        end
                    end else if (is_mrd) begin
                        dwa <= addr[BAR_AW-1:2]; rem <= len; bc <= read_bc; off <= first_off(fbe);
                        status <= 3'b000; is_lk <= 1'b0;
                        zero_len <= (len == 11'd1 && fbe == 4'd0);
                        st <= S_RSETUP;
                    end else begin                             // unsupported non-posted request
                        err_unsupported <= 1'b1; status <= 3'b001; is_lk <= is_mrdlk; rem <= 0;
                        cstart <= addr[BAR_AW-1:2];
                        bc  <= is_mrdlk ? read_bc : 13'd4;
                        off <= is_mrdlk ? first_off(fbe) : 2'd0;
                        st  <= S_H0;
                    end
                end

                // ---- memory write ----
                S_WSTART: begin
                    if (wbe != 4'd0) begin
                        m_axil_awvalid <= 1'b1; m_axil_wvalid <= 1'b1;
                        m_axil_wdata <= buffer[idx]; m_axil_wstrb <= wbe;
                        st <= S_WWAIT;
                    end else begin                             // zero-length write: no AXI access
                        st <= S_RX; idx <= 0;
                    end
                end
                S_WWAIT: begin
                    if (m_axil_awready) m_axil_awvalid <= 1'b0;
                    if (m_axil_wready)  m_axil_wvalid  <= 1'b0;
                    if (m_axil_bready && m_axil_bvalid) begin
                        if (m_axil_bresp != 2'b00) err_axi <= 1'b1;
                        first <= 1'b0; rem <= rem - 11'd1; dwa <= dwa + 1'b1; idx <= idx + 1'b1;
                        if (rem == 11'd1) begin st <= S_RX; idx <= 0; end
                        else st <= S_WSTART;
                    end
                end

                // ---- memory read ----
                S_RSETUP: begin
                    chunk <= (rem < to_bound) ? rem : to_bound;
                    cstart <= dwa; idx <= 0; st <= S_RSTART;
                end
                S_RSTART: begin
                    if (zero_len) st <= S_H0;                  // data value is "don't care"
                    else begin m_axil_arvalid <= 1'b1; st <= S_RWAIT; end
                end
                S_RWAIT: begin
                    if (m_axil_arready) m_axil_arvalid <= 1'b0;
                    if (m_axil_rready && m_axil_rvalid) begin
                        if (m_axil_rresp != 2'b00) begin
                            err_axi <= 1'b1; status <= 3'b100;   // Completer Abort
                            st <= S_H0;
                        end else if (last_data) begin
                            dwa <= dwa + 1'b1; idx <= 0; st <= S_H0;
                        end else begin
                            idx <= idx + 1'b1; dwa <= dwa + 1'b1; st <= S_RSTART;
                        end
                    end
                end

                // ---- completion ----
                S_H0: if (tx_tready) st <= S_H1;
                S_H1: if (tx_tready) st <= S_H2;
                S_H2: if (tx_tready) begin idx <= 0; st <= cpl_data ? S_DATA : S_RX; end
                S_DATA: if (tx_tready) begin
                    if (last_data) st <= S_NEXT;
                    else idx <= idx + 1'b1;
                end
                S_NEXT: begin
                    idx <= 0;
                    if (rem == chunk) st <= S_RX;
                    else begin
                        rem <= rem - chunk;
                        bc <= bc - ({chunk, 2'b00} - {11'd0, off}); off <= 2'd0;
                        st <= S_RSETUP;
                    end
                end
                default: st <= S_RX;
            endcase
        end
    end

    // ---------------- payload buffer: one write port ----------------
    // written by the receiver (write data) or by the AXI read channel (read data)
    wire          rx_wr  = rx_tvalid && rx_tready && !in_hdr && (didx < MPS_DW);
    wire          rd_wr  = (st == S_RWAIT) && m_axil_rready && m_axil_rvalid;
    wire          zl_wr  = (st == S_RSTART) && zero_len;       // zero-length reads return 0
    wire          buf_we = rx_wr || rd_wr || zl_wr;
    wire [PW-1:0] buf_wa = rx_wr ? didx[PW-1:0] : rd_wr ? idx : {PW{1'b0}};
    wire [31:0]   buf_wd = rx_wr ? rx_tdata : rd_wr ? m_axil_rdata : 32'd0;
    always @(posedge clk) if (buf_we) buffer[buf_wa] <= buf_wd;
endmodule
