// -----------------------------------------------------------------------------
// eth_mac_tx : full-duplex Ethernet transmitter, AXI4-Stream in, GMII/MII out.
//
//  Adds preamble + SFD, pads to 60 bytes, appends the FCS and keeps a 12-byte
//  inter-frame gap. cfg_mii = 0: one byte per clock (GMII, 1000 Mbit/s).
//  cfg_mii = 1: one nibble per clock, low nibble first, on txd[3:0]
//  (MII, 10/100 Mbit/s).
//  A frame must be supplied without gaps. If s_tvalid drops inside a frame the
//  frame is ended with tx_er and the rest of it is discarded. s_tuser = 1 on any
//  byte spoils the frame (tx_er and an inverted FCS).
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module eth_mac_tx #(
    parameter TARGET = "FPGA"
) (
    input  wire       clk,
    input  wire       rst,          // synchronous, active high
    input  wire       cfg_mii,      // change only while idle

    input  wire [7:0] s_tdata,
    input  wire       s_tvalid,
    output wire       s_tready,
    input  wire       s_tlast,
    input  wire       s_tuser,

    output wire [7:0] gmii_txd,
    output wire       gmii_tx_en,
    output wire       gmii_tx_er,

    output reg        underrun      // 1-cycle pulse
);
    localparam IDLE = 3'd0, PRE = 3'd1, DATA = 3'd2, PAD = 3'd3,
               FCS = 3'd4, DROP = 3'd5, IFG = 3'd6;

    function [31:0] crc32_byte(input [31:0] c, input [7:0] d);
        integer i; reg [31:0] r;
        begin
            r = c ^ {24'd0, d};
            for (i = 0; i < 8; i = i + 1) r = r[0] ? (r >> 1) ^ 32'hEDB88320 : (r >> 1);
            crc32_byte = r;
        end
    endfunction

    reg [2:0]  state;
    reg [6:0]  len;                 // bytes sent after the SFD, saturates
    reg [3:0]  cnt;
    reg [31:0] crc;
    reg        bad, phase;
    reg [3:0]  hi;

    wire start = !cfg_mii || !phase;            // first (or only) clock of a byte
    assign s_tready = start && (state == DATA || state == DROP);

    reg [7:0] b;                                // byte for this byte time
    reg       en, er;
    always @* begin
        b = 8'h00; en = 1'b0; er = 1'b0;
        case (state)
            IDLE: if (s_tvalid) begin b = 8'h55; en = 1'b1; end
            PRE:  begin b = (cnt == 4'd7) ? 8'hD5 : 8'h55; en = 1'b1; end
            DATA: begin b = s_tdata; en = 1'b1; er = !s_tvalid || s_tuser; end
            PAD:  begin en = 1'b1; end
            FCS:  begin
                b  = (crc >> {cnt[1:0], 3'b000}) ^ (bad ? 8'h00 : 8'hFF);
                en = 1'b1; er = bad;
            end
            default: ;
        endcase
    end

    // output registers (placed in the I/O cells on FPGA)
    wire [7:0] txd_d = start ? (cfg_mii ? {4'd0, b[3:0]} : b) : {4'd0, hi};
    generate
        if (TARGET == "FPGA") begin : g_fpga
            (* IOB = "TRUE" *) reg [7:0] txd_q = 8'd0;
            (* IOB = "TRUE" *) reg       en_q = 1'b0, er_q = 1'b0;
            always @(posedge clk) begin
                txd_q <= txd_d;
                if (rst) begin en_q <= 1'b0; er_q <= 1'b0; end
                else if (start) begin en_q <= en; er_q <= er; end
            end
            assign gmii_txd = txd_q; assign gmii_tx_en = en_q; assign gmii_tx_er = er_q;
        end else begin : g_asic
            reg [7:0] txd_q;
            reg       en_q, er_q;
            always @(posedge clk) begin
                txd_q <= txd_d;
                if (rst) begin en_q <= 1'b0; er_q <= 1'b0; end
                else if (start) begin en_q <= en; er_q <= er; end
            end
            assign gmii_txd = txd_q; assign gmii_tx_en = en_q; assign gmii_tx_er = er_q;
        end
    endgenerate

    always @(posedge clk) begin
        underrun <= 1'b0;
        if (rst) begin
            state <= IDLE; len <= 0; cnt <= 0; crc <= 32'hFFFFFFFF; bad <= 0; phase <= 0; hi <= 0;
        end else begin
            phase <= cfg_mii && !phase;
            if (start) begin
                hi <= b[7:4];
                case (state)
                    IDLE: if (s_tvalid) begin state <= PRE; cnt <= 4'd1; end
                    PRE: begin
                        cnt <= cnt + 1'b1;
                        if (cnt == 4'd7) begin state <= DATA; crc <= 32'hFFFFFFFF; len <= 0; bad <= 0; end
                    end
                    DATA: begin
                        if (!s_tvalid) begin
                            underrun <= 1'b1; state <= DROP;
                        end else begin
                            crc <= crc32_byte(crc, s_tdata);
                            if (!len[6]) len <= len + 1'b1;
                            if (s_tuser) bad <= 1'b1;
                            if (s_tlast) begin
                                cnt <= 0;
                                state <= (len < 7'd59) ? PAD : FCS;
                            end
                        end
                    end
                    PAD: begin
                        crc <= crc32_byte(crc, 8'h00);
                        len <= len + 1'b1;
                        if (len == 7'd59) begin state <= FCS; cnt <= 0; end
                    end
                    FCS: begin
                        cnt <= cnt + 1'b1;
                        if (cnt == 4'd3) begin state <= IFG; cnt <= 0; end
                    end
                    DROP: if (s_tvalid && s_tlast) begin state <= IFG; cnt <= 0; end
                    IFG: begin
                        cnt <= cnt + 1'b1;
                        if (cnt == 4'd11) state <= IDLE;
                    end
                    default: state <= IDLE;
                endcase
            end
        end
    end
endmodule
