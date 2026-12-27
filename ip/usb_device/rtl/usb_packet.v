// -----------------------------------------------------------------------------
// usb_packet : USB packet engine on a UTMI-style byte interface (link layer).
//
//  RX: checks the PID, CRC5 of tokens and CRC16 of data packets, strips the CRC
//      from the payload and reports one `pkt_done` pulse per packet.
//  TX: sends a handshake, or a data packet whose payload is pulled from a
//      first-word-fall-through source (pl_valid low = end of payload) and whose
//      CRC16 is appended.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module usb_packet #(
    parameter TARGET = "FPGA"
) (
    input  wire        clk,
    input  wire        rst,

    // UTMI-style side
    input  wire        rx_active,
    input  wire        rx_valid,
    input  wire [7:0]  rx_data,
    input  wire        rx_error,
    output wire        tx_valid,
    output wire [7:0]  tx_data,
    input  wire        tx_ready,

    // received packets
    output reg         pkt_done,         // 1-cycle pulse at the end of a packet
    output reg         pkt_ok,           // PID, length and CRC all good
    output reg  [3:0]  pkt_pid,
    output reg  [10:0] pkt_field,        // token: {endp[3:0], addr[6:0]} / SOF: frame number
    output reg         d_valid,          // payload byte of a data packet (CRC removed)
    output reg  [7:0]  d_data,

    // transmit requests
    input  wire        tx_start,         // pulse; ignored while tx_busy
    input  wire [3:0]  tx_pid,           // data PID when tx_pid[1:0] == 2'b11
    input  wire        pl_valid,
    input  wire [7:0]  pl_data,
    output wire        pl_ready,
    output wire        tx_busy
);
    function [15:0] crc16_byte(input [15:0] c, input [7:0] d);
        integer i;
        reg [15:0] r;
        begin
            r = c;
            for (i = 0; i < 8; i = i + 1)
                r = (r[0] ^ d[i]) ? ((r >> 1) ^ 16'hA001) : (r >> 1);
            crc16_byte = r;
        end
    endfunction

    function [4:0] crc5_byte(input [4:0] c, input [7:0] d);
        integer i;
        reg [4:0] r;
        begin
            r = c;
            for (i = 0; i < 8; i = i + 1)
                r = (r[0] ^ d[i]) ? ((r >> 1) ^ 5'h14) : (r >> 1);
            crc5_byte = r;
        end
    endfunction

    // ---------------- receive ----------------
    reg        act_d, err, pid_good;
    reg [1:0]  nbytes;                   // bytes after the PID, saturating at 3
    reg        have_pid;
    reg [7:0]  b0, b1;                   // last two bytes (CRC delay line)
    reg [15:0] rcrc16;
    reg [4:0]  rcrc5;

    always @(posedge clk) begin
        if (rst) begin
            act_d <= 0; err <= 0; pid_good <= 0; nbytes <= 0; have_pid <= 0; b0 <= 0; b1 <= 0;
            rcrc16 <= 16'hFFFF; rcrc5 <= 5'h1F;
            pkt_done <= 0; pkt_ok <= 0; pkt_pid <= 0; pkt_field <= 0; d_valid <= 0; d_data <= 0;
        end else begin
            act_d    <= rx_active;
            pkt_done <= 1'b0;
            d_valid  <= 1'b0;
            if (rx_active && !act_d) begin
                have_pid <= 0; nbytes <= 0; err <= 0; pid_good <= 0;
                rcrc16 <= 16'hFFFF; rcrc5 <= 5'h1F;
            end
            if (rx_active && rx_error) err <= 1'b1;
            if (rx_active && rx_valid) begin
                if (!have_pid || !act_d) begin
                    have_pid <= 1'b1;
                    pkt_pid  <= rx_data[3:0];
                    pid_good <= (rx_data[7:4] == ~rx_data[3:0]);
                end else begin
                    rcrc16 <= crc16_byte(rcrc16, rx_data);
                    rcrc5  <= crc5_byte(rcrc5, rx_data);
                    b1 <= b0; b0 <= rx_data;
                    if (nbytes != 2'd3) nbytes <= nbytes + 1'b1;
                    if (nbytes >= 2'd2 && pkt_pid[1:0] == 2'b11) begin d_valid <= 1'b1; d_data <= b1; end
                end
            end
            if (!rx_active && act_d && have_pid) begin
                pkt_done <= 1'b1;
                have_pid <= 1'b0;
                if (pkt_pid[1:0] == 2'b10)                       // handshake
                    pkt_ok <= pid_good && !err && nbytes == 2'd0;
                else if (pkt_pid[1:0] == 2'b11)                  // data
                    pkt_ok <= pid_good && !err && nbytes >= 2'd2 && rcrc16 == 16'hB001;
                else begin                                       // token / SOF / PING
                    pkt_ok <= pid_good && !err && nbytes == 2'd2 && rcrc5 == 5'h06;
                    pkt_field <= {b0[2:0], b1};
                end
            end
        end
    end

    // ---------------- transmit ----------------
    localparam X_IDLE = 2'd0, X_PID = 2'd1, X_DATA = 2'd2, X_CRC = 2'd3;
    reg [1:0]  xs;
    reg [3:0]  xpid;
    reg [15:0] xcrc;

    wire in_payload = (xs == X_DATA) && pl_valid;
    assign tx_busy  = (xs != X_IDLE);
    assign tx_valid = (xs != X_IDLE);
    assign tx_data  = (xs == X_PID) ? {~xpid, xpid} :
                      in_payload    ? pl_data :
                      (xs == X_DATA) ? ~xcrc[7:0] : ~xcrc[15:8];
    assign pl_ready = in_payload && tx_ready;

    always @(posedge clk) begin
        if (rst) begin
            xs <= X_IDLE; xpid <= 0; xcrc <= 16'hFFFF;
        end else begin
            case (xs)
                X_IDLE: if (tx_start) begin xs <= X_PID; xpid <= tx_pid; xcrc <= 16'hFFFF; end
                X_PID:  if (tx_ready) xs <= (xpid[1:0] == 2'b11) ? X_DATA : X_IDLE;
                X_DATA: if (tx_ready) begin
                    if (pl_valid) xcrc <= crc16_byte(xcrc, pl_data);
                    else xs <= X_CRC;
                end
                X_CRC:  if (tx_ready) xs <= X_IDLE;
            endcase
        end
    end
endmodule
