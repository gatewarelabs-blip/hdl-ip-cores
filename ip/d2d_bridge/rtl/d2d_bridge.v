// -----------------------------------------------------------------------------
// d2d_bridge (BASIC) : AXI4-Lite to AXI4-Lite chip-to-chip bridge.
//
// Put one instance on each chip and cross-connect the link pins. Each instance
// has an AXI4-Lite slave port (s_axil, accesses that go to the other chip) and
// an AXI4-Lite master port (m_axil, accesses that arrive from the other chip).
//
//  * Link: parallel source-synchronous, LANES data wires (8, 16 or 32), one
//    frame wire and a forwarded clock. The two chips may use any clocks.
//  * Every frame carries a CRC-32. A damaged frame is discarded, never used.
//  * No retry: an access whose request or response is lost ends with SLVERR
//    after TIMEOUT cycles, so the local master never hangs. A write that ends
//    with SLVERR may or may not have been carried out on the other chip.
//  * One write and one read outstanding in each direction.
//
// The advanced edition adds AXI4 bursts, credits, retry and replay, run-time
// link width and error statistics.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module d2d_bridge #(
    parameter TARGET  = "FPGA",
    parameter LANES   = 16,          // 8, 16 or 32
    parameter AW      = 32,          // up to 32
    parameter TIMEOUT = 1024         // clk cycles; must exceed the round trip
) (
    input  wire             clk,
    input  wire             aresetn,

    // ---- local master -> remote ----
    input  wire [AW-1:0]    s_axil_awaddr,
    input  wire             s_axil_awvalid,
    output wire             s_axil_awready,
    input  wire [31:0]      s_axil_wdata,
    input  wire [3:0]       s_axil_wstrb,
    input  wire             s_axil_wvalid,
    output wire             s_axil_wready,
    output reg  [1:0]       s_axil_bresp,
    output reg              s_axil_bvalid,
    input  wire             s_axil_bready,
    input  wire [AW-1:0]    s_axil_araddr,
    input  wire             s_axil_arvalid,
    output wire             s_axil_arready,
    output reg  [31:0]      s_axil_rdata,
    output reg  [1:0]       s_axil_rresp,
    output reg              s_axil_rvalid,
    input  wire             s_axil_rready,

    // ---- remote -> local slaves ----
    output reg  [AW-1:0]    m_axil_awaddr,
    output reg              m_axil_awvalid,
    input  wire             m_axil_awready,
    output reg  [31:0]      m_axil_wdata,
    output reg  [3:0]       m_axil_wstrb,
    output reg              m_axil_wvalid,
    input  wire             m_axil_wready,
    input  wire [1:0]       m_axil_bresp,
    input  wire             m_axil_bvalid,
    output wire             m_axil_bready,
    output reg  [AW-1:0]    m_axil_araddr,
    output reg              m_axil_arvalid,
    input  wire             m_axil_arready,
    input  wire [31:0]      m_axil_rdata,
    input  wire [1:0]       m_axil_rresp,
    input  wire             m_axil_rvalid,
    output wire             m_axil_rready,

    // ---- link ----
    output wire             link_tx_clk,
    output reg  [LANES-1:0] link_tx_data,
    output reg              link_tx_frame,
    input  wire             rclk,            // the other chip's link_tx_clk
    input  wire [LANES-1:0] link_rx_data,
    input  wire             link_rx_frame,

    output reg  [15:0]      stat_crc_errors, // damaged frames received
    output reg  [15:0]      stat_timeouts    // local accesses ended by timeout
);
    localparam [3:0] T_WREQ = 4'h1, T_RREQ = 4'h2, T_WRSP = 4'h3, T_RRSP = 4'h4;
    localparam BEATS = 32 / LANES;

    function [31:0] crc32w(input [31:0] c, input [31:0] d);
        integer i;
        begin
            crc32w = c;
            for (i = 31; i >= 0; i = i - 1)
                crc32w = {crc32w[30:0], 1'b0} ^ ((crc32w[31] ^ d[i]) ? 32'h04C11DB7 : 32'h0);
        end
    endfunction

    // =====================================================================
    // Receive, in the rclk domain: assemble, check, hand over by toggle
    // =====================================================================
    reg [1:0] rrst_sy;
    always @(posedge rclk or negedge aresetn)
        if (!aresetn) rrst_sy <= 2'b00;
        else          rrst_sy <= {rrst_sy[0], 1'b1};
    wire rrstn = rrst_sy[1];

    reg [LANES-1:0] rx_d;
    reg             rx_f;
    always @(posedge rclk) begin rx_d <= link_rx_data; rx_f <= link_rx_frame; end

    reg  [31:0] sh, held, w0, w1, w2;
    reg  [1:0]  beat;
    reg  [2:0]  nw;                 // complete words seen (saturates at 7)
    reg  [31:0] crc;
    reg         inframe, have_held;
    wire [31:0] sh_next = (LANES == 32) ? rx_d : ((sh << LANES) | rx_d);
    wire        word_ok = rx_f && (beat == BEATS - 1);

    reg         t_wreq, t_rreq, t_wrsp, t_rrsp, t_bad;
    reg  [31:0] q_waddr, q_wdata, q_raddr, q_rdata;
    reg  [3:0]  q_wstrb, q_wtag, q_rtag, p_wtag, p_rtag;
    reg  [1:0]  q_wresp, q_rresp;

    wire [3:0]  f_type = w0[31:28], f_tag = w0[27:24], f_strb = w0[23:20];
    wire [1:0]  f_resp = w0[19:18];
    wire [2:0]  f_words = (f_type == T_WREQ) ? 3'd3 : (f_type == T_WRSP) ? 3'd1 : 3'd2;
    wire        f_good = have_held && (beat == 0) && (held == crc) && (nw == f_words + 3'd1) &&
                         (f_type >= T_WREQ) && (f_type <= T_RRSP);

    always @(posedge rclk or negedge rrstn) begin
        if (!rrstn) begin
            beat <= 0; nw <= 0; crc <= 32'hFFFFFFFF; inframe <= 0; have_held <= 0;
            t_wreq <= 0; t_rreq <= 0; t_wrsp <= 0; t_rrsp <= 0; t_bad <= 0;
        end else if (rx_f) begin
            inframe <= 1;
            sh      <= sh_next;
            beat    <= word_ok ? 2'd0 : beat + 2'd1;
            if (word_ok) begin
                held      <= sh_next;
                have_held <= 1;
                if (nw != 7) nw <= nw + 3'd1;
                if (have_held) begin
                    crc <= crc32w(crc, held);
                    if (nw == 1) w0 <= held;
                    if (nw == 2) w1 <= held;
                    if (nw == 3) w2 <= held;
                end
            end
        end else begin
            beat <= 0; nw <= 0; crc <= 32'hFFFFFFFF; inframe <= 0; have_held <= 0;
            if (inframe) begin
                if (!f_good) t_bad <= ~t_bad;
                else case (f_type)
                    T_WREQ: begin q_waddr <= w1; q_wdata <= w2; q_wstrb <= f_strb; q_wtag <= f_tag; t_wreq <= ~t_wreq; end
                    T_RREQ: begin q_raddr <= w1; q_rtag <= f_tag; t_rreq <= ~t_rreq; end
                    T_WRSP: begin q_wresp <= f_resp; p_wtag <= f_tag; t_wrsp <= ~t_wrsp; end
                    default: begin q_rresp <= f_resp; q_rdata <= w1; p_rtag <= f_tag; t_rrsp <= ~t_rrsp; end
                endcase
            end
        end
    end

    reg [2:0] y_wreq, y_rreq, y_wrsp, y_rrsp, y_bad;
    always @(posedge clk) begin
        if (!aresetn) begin
            y_wreq <= 0; y_rreq <= 0; y_wrsp <= 0; y_rrsp <= 0; y_bad <= 0;
        end else begin
            y_wreq <= {y_wreq[1:0], t_wreq};
            y_rreq <= {y_rreq[1:0], t_rreq};
            y_wrsp <= {y_wrsp[1:0], t_wrsp};
            y_rrsp <= {y_rrsp[1:0], t_rrsp};
            y_bad  <= {y_bad[1:0], t_bad};
        end
    end
    wire got_wreq = y_wreq[2] ^ y_wreq[1];
    wire got_rreq = y_rreq[2] ^ y_rreq[1];
    wire got_wrsp = y_wrsp[2] ^ y_wrsp[1];
    wire got_rrsp = y_rrsp[2] ^ y_rrsp[1];
    wire got_bad  = y_bad[2]  ^ y_bad[1];

    // =====================================================================
    // Local master side (requester)
    // =====================================================================
    reg         w_wait, r_wait, send_wreq, send_rreq;
    reg  [3:0]  w_tag, r_tag, wstrb_r;
    reg  [31:0] waddr_r, wdata_r, raddr_r;
    reg  [31:0] w_timer, r_timer;

    wire wr_take = !w_wait && !s_axil_bvalid && !send_wreq && s_axil_awvalid && s_axil_wvalid;
    wire rd_take = !r_wait && !s_axil_rvalid && !send_rreq && s_axil_arvalid;
    assign s_axil_awready = wr_take;
    assign s_axil_wready  = wr_take;
    assign s_axil_arready = rd_take;

    wire w_done = w_wait && got_wrsp && (p_wtag == w_tag);
    wire r_done = r_wait && got_rrsp && (p_rtag == r_tag);
    wire w_to   = w_wait && !w_done && (w_timer >= TIMEOUT - 1);
    wire r_to   = r_wait && !r_done && (r_timer >= TIMEOUT - 1);

    // =====================================================================
    // Remote access side (responder), one write and one read
    // =====================================================================
    reg        ex_w, ex_r, send_wrsp, send_rrsp;
    reg [3:0]  ex_wtag, ex_rtag;
    reg [1:0]  wresp_r, rresp_r;
    reg [31:0] rdata_r;
    assign m_axil_bready = ex_w && !send_wrsp;
    assign m_axil_rready = ex_r && !send_rrsp;

    // =====================================================================
    // Transmitter
    // =====================================================================
    reg        busy;
    reg [1:0]  gap, tbeat;
    reg [2:0]  widx, nwords;          // nwords = header + payload
    reg [31:0] tw0, tw1, tw2, tcrc;

    wire       can_start = !busy && (gap == 0);
    wire       st_wrsp = can_start && send_wrsp;
    wire       st_rrsp = can_start && !send_wrsp && send_rrsp;
    wire       st_wreq = can_start && !send_wrsp && !send_rrsp && send_wreq;
    wire       st_rreq = can_start && !send_wrsp && !send_rrsp && !send_wreq && send_rreq;

    wire [31:0] cur = (widx == nwords) ? tcrc : (widx == 0) ? tw0 : (widx == 1) ? tw1 : tw2;

    d2d_bridge_clkfwd #(.TARGET(TARGET)) u_clk (.clk(clk), .clk_out(link_tx_clk));

    always @(posedge clk) begin
        if (!aresetn) begin
            busy <= 0; gap <= 0; tbeat <= 0; widx <= 0; link_tx_frame <= 0; link_tx_data <= 0;
        end else begin
            link_tx_frame <= busy;
            link_tx_data  <= busy ? (cur >> (32 - LANES * (tbeat + 1))) : {LANES{1'b0}};
            if (gap != 0) gap <= gap - 2'd1;
            if (st_wrsp || st_rrsp || st_wreq || st_rreq) begin
                busy <= 1; widx <= 0; tbeat <= 0; tcrc <= 32'hFFFFFFFF;
                if (st_wrsp) begin tw0 <= {T_WRSP, ex_wtag, 4'h0, wresp_r, 18'h0}; nwords <= 1; end
                if (st_rrsp) begin tw0 <= {T_RRSP, ex_rtag, 4'h0, rresp_r, 18'h0}; tw1 <= rdata_r; nwords <= 2; end
                if (st_wreq) begin tw0 <= {T_WREQ, w_tag, wstrb_r, 20'h0}; tw1 <= waddr_r; tw2 <= wdata_r; nwords <= 3; end
                if (st_rreq) begin tw0 <= {T_RREQ, r_tag, 24'h0}; tw1 <= raddr_r; nwords <= 2; end
            end else if (busy) begin
                if (tbeat == BEATS - 1) begin
                    tbeat <= 0;
                    widx  <= widx + 3'd1;
                    if (widx != nwords) tcrc <= crc32w(tcrc, cur);
                    else begin busy <= 0; gap <= 2'd3; end
                end else
                    tbeat <= tbeat + 2'd1;
            end
        end
    end

    always @(posedge clk) begin
        if (!aresetn) begin
            w_wait <= 0; r_wait <= 0; send_wreq <= 0; send_rreq <= 0; w_tag <= 0; r_tag <= 0;
            s_axil_bvalid <= 0; s_axil_rvalid <= 0; s_axil_bresp <= 0; s_axil_rresp <= 0;
            s_axil_rdata <= 0; w_timer <= 0; r_timer <= 0;
            ex_w <= 0; ex_r <= 0; send_wrsp <= 0; send_rrsp <= 0;
            m_axil_awvalid <= 0; m_axil_wvalid <= 0; m_axil_arvalid <= 0;
            stat_crc_errors <= 0; stat_timeouts <= 0;
        end else begin
            if (got_bad && stat_crc_errors != 16'hFFFF) stat_crc_errors <= stat_crc_errors + 16'd1;
            if ((w_to || r_to) && stat_timeouts != 16'hFFFF)
                stat_timeouts <= stat_timeouts + ((w_to && r_to) ? 16'd2 : 16'd1);

            // ---- writes from the local master ----
            if (s_axil_bvalid && s_axil_bready) s_axil_bvalid <= 0;
            if (st_wreq) send_wreq <= 0;
            if (w_wait) w_timer <= w_timer + 1;
            if (wr_take) begin
                waddr_r <= s_axil_awaddr; wdata_r <= s_axil_wdata; wstrb_r <= s_axil_wstrb;
                w_tag <= w_tag + 4'd1; w_wait <= 1; send_wreq <= 1; w_timer <= 0;
            end
            if (w_done || w_to) begin
                w_wait <= 0; send_wreq <= 0; s_axil_bvalid <= 1;
                s_axil_bresp <= w_done ? q_wresp : 2'b10;
            end

            // ---- reads from the local master ----
            if (s_axil_rvalid && s_axil_rready) s_axil_rvalid <= 0;
            if (st_rreq) send_rreq <= 0;
            if (r_wait) r_timer <= r_timer + 1;
            if (rd_take) begin
                raddr_r <= s_axil_araddr; r_tag <= r_tag + 4'd1; r_wait <= 1; send_rreq <= 1; r_timer <= 0;
            end
            if (r_done || r_to) begin
                r_wait <= 0; send_rreq <= 0; s_axil_rvalid <= 1;
                s_axil_rresp <= r_done ? q_rresp : 2'b10;
                s_axil_rdata <= r_done ? q_rdata : 32'h0;
            end

            // ---- writes from the other chip (dropped while one is running) ----
            if (got_wreq && !ex_w) begin
                ex_w <= 1; ex_wtag <= q_wtag;
                m_axil_awaddr <= q_waddr; m_axil_wdata <= q_wdata; m_axil_wstrb <= q_wstrb;
                m_axil_awvalid <= 1; m_axil_wvalid <= 1;
            end
            if (m_axil_awvalid && m_axil_awready) m_axil_awvalid <= 0;
            if (m_axil_wvalid && m_axil_wready) m_axil_wvalid <= 0;
            if (m_axil_bvalid && m_axil_bready) begin wresp_r <= m_axil_bresp; send_wrsp <= 1; end
            if (st_wrsp) begin send_wrsp <= 0; ex_w <= 0; end

            // ---- reads from the other chip ----
            if (got_rreq && !ex_r) begin
                ex_r <= 1; ex_rtag <= q_rtag; m_axil_araddr <= q_raddr; m_axil_arvalid <= 1;
            end
            if (m_axil_arvalid && m_axil_arready) m_axil_arvalid <= 0;
            if (m_axil_rvalid && m_axil_rready) begin
                rdata_r <= m_axil_rdata; rresp_r <= m_axil_rresp; send_rrsp <= 1;
            end
            if (st_rrsp) begin send_rrsp <= 0; ex_r <= 0; end
        end
    end
endmodule
