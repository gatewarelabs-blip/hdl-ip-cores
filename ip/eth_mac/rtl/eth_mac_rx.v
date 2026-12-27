// -----------------------------------------------------------------------------
// eth_mac_rx : full-duplex Ethernet receiver, GMII/MII in, AXI4-Stream out.
//
//  Finds the SFD, strips preamble and FCS and checks the FCS. There is no
//  m_tready: the line cannot be paused, so the sink must take every byte.
//  m_tuser is valid with m_tlast: 1 = bad frame (FCS, rx_er, shorter than 64 or
//  longer than MAX_FRAME bytes). Frames of fewer than 5 bytes are ignored.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module eth_mac_rx #(
    parameter TARGET = "FPGA",
    parameter MAX_FRAME = 1522      // bytes including FCS
) (
    input  wire       rclk,
    input  wire       rrst,
    input  wire       cfg_mii,

    input  wire [7:0] gmii_rxd,
    input  wire       gmii_rx_dv,
    input  wire       gmii_rx_er,

    output reg  [7:0] m_tdata,
    output reg        m_tvalid,
    output reg        m_tlast,
    output reg        m_tuser,

    // one record for every carrier burst, issued when the burst ends
    output reg         st_valid,
    output reg  [3:0]  st_code,           // 0 ok 1 no SFD 2 runt 3 rx_er 4 FCS 5 too long
    output reg  [15:0] st_len,            // bytes after the SFD, FCS included
    output reg  [7:0]  st_preamble,       // preamble bytes before the SFD
    output reg  [15:0] st_gap             // idle byte times before the burst
);
    function [31:0] crc32_byte(input [31:0] c, input [7:0] d);
        integer i; reg [31:0] r;
        begin
            r = c ^ {24'd0, d};
            for (i = 0; i < 8; i = i + 1) r = r[0] ? (r >> 1) ^ 32'hEDB88320 : (r >> 1);
            crc32_byte = r;
        end
    endfunction

    // input registers (placed in the I/O cells on FPGA)
    wire [7:0] rxd;
    wire       dv, rxer;
    generate
        if (TARGET == "FPGA") begin : g_fpga
            (* IOB = "TRUE" *) reg [7:0] d_q = 8'd0;
            (* IOB = "TRUE" *) reg       dv_q = 1'b0, er_q = 1'b0;
            always @(posedge rclk) begin d_q <= gmii_rxd; dv_q <= gmii_rx_dv; er_q <= gmii_rx_er; end
            assign rxd = d_q; assign dv = dv_q; assign rxer = er_q;
        end else begin : g_asic
            reg [7:0] d_q;
            reg       dv_q, er_q;
            always @(posedge rclk) begin d_q <= gmii_rxd; dv_q <= gmii_rx_dv; er_q <= gmii_rx_er; end
            assign rxd = d_q; assign dv = dv_q; assign rxer = er_q;
        end
    endgenerate

    reg        in_frame, odd;
    reg [3:0]  prev;
    reg [7:0]  sh0, sh1, sh2, sh3, sh4;
    reg [2:0]  fill;
    reg [15:0] len;
    reg [31:0] crc;
    reg        err;

    wire sfd = cfg_mii ? (rxd[3:0] == 4'hD && prev == 4'h5) : (rxd == 8'hD5);
    wire byte_v = in_frame && dv && (!cfg_mii || odd);
    wire [7:0] byte_d = cfg_mii ? {rxd[3:0], prev} : rxd;
    wire eof = in_frame && !dv;


    // ------------------------------------------------ wire telemetry
    reg        carrier, sfd_seen, half_p, half_g;
    reg [7:0]  pre_cnt, pre_len;
    reg [15:0] gap_cnt, gap_len;
    wire       burst_end = carrier && !dv;

    // preamble bytes before the SFD and idle byte times before each carrier burst
    always @(posedge rclk) begin
        if (rrst) begin
            carrier <= 0; sfd_seen <= 0; half_p <= 0; half_g <= 0;
            pre_cnt <= 0; pre_len <= 0; gap_cnt <= 0; gap_len <= 0;
        end else begin
            carrier <= dv;
            if (dv) begin
                gap_cnt <= 0; half_g <= 0;
                if (!carrier) begin gap_len <= gap_cnt; sfd_seen <= 0; end
                if (!in_frame) begin
                    if (sfd) begin sfd_seen <= 1'b1; pre_len <= pre_cnt; end
                    else begin
                        half_p <= cfg_mii && !half_p;
                        if ((!cfg_mii || half_p) && pre_cnt != 8'hFF) pre_cnt <= pre_cnt + 1'b1;
                    end
                end
            end else begin
                pre_cnt <= 0; half_p <= 0;
                half_g <= cfg_mii && !half_g;
                if ((!cfg_mii || half_g) && gap_cnt != 16'hFFFF) gap_cnt <= gap_cnt + 1'b1;
            end
        end
    end

    // exactly one verdict per burst
    always @(posedge rclk) begin
        st_valid <= 1'b0;
        if (rrst) begin
            st_code <= 0; st_len <= 0; st_preamble <= 0; st_gap <= 0;
        end else if (burst_end) begin
            st_valid    <= 1'b1;
            st_gap      <= gap_len;
            st_len      <= sfd_seen ? len : 16'd0;
            st_preamble <= sfd_seen ? pre_len : pre_cnt;
            st_code     <= !sfd_seen ? 4'd1 : (len < 16'd64) ? 4'd2 : err ? 4'd3 :
                           (crc != 32'hDEBB20E3) ? 4'd4 : (len > MAX_FRAME) ? 4'd5 : 4'd0;
        end
    end

    always @(posedge rclk) begin
        m_tvalid <= 1'b0;
        if (rrst) begin
            in_frame <= 0; odd <= 0; prev <= 0; fill <= 0; len <= 0; crc <= 32'hFFFFFFFF; err <= 0;
            m_tdata <= 0; m_tlast <= 0; m_tuser <= 0;
            sh0 <= 0; sh1 <= 0; sh2 <= 0; sh3 <= 0; sh4 <= 0;
        end else begin
            prev <= dv ? rxd[3:0] : 4'h0;
            if (!in_frame) begin
                odd <= 0; fill <= 0; len <= 0; crc <= 32'hFFFFFFFF; err <= 0;
                if (dv && sfd) in_frame <= 1'b1;
            end else begin
                if (dv && rxer) err <= 1'b1;
                if (dv) odd <= !odd;
                if (byte_v) begin
                    crc <= crc32_byte(crc, byte_d);
                    if (len != 16'hFFFF) len <= len + 1'b1;
                    {sh4, sh3, sh2, sh1, sh0} <= {sh3, sh2, sh1, sh0, byte_d};
                    if (fill == 3'd5) begin
                        m_tvalid <= 1'b1; m_tdata <= sh4; m_tlast <= 1'b0; m_tuser <= 1'b0;
                    end else fill <= fill + 1'b1;
                end
                if (eof) begin
                    in_frame <= 1'b0;
                    if (fill == 3'd5) begin
                        m_tvalid <= 1'b1; m_tdata <= sh4; m_tlast <= 1'b1;
                        m_tuser  <= err || (crc != 32'hDEBB20E3) || (len < 16'd64) || (len > MAX_FRAME);
                    end
                end
            end
        end
    end
endmodule
