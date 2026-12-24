// -----------------------------------------------------------------------------
// spi_master : run-time configurable single-word SPI master.
//
//  Configuration inputs (latched when a transfer is accepted, so they can change
//  between words - e.g. to talk to different slaves on one bus):
//    cfg_div       sclk = clk / (2*cfg_div), cfg_div >= 2 (16 bit)
//    cfg_cpol      idle level of sclk
//    cfg_cpha      0: sample on leading edge; 1: sample on trailing edge
//    cfg_bits      word length 2 .. DW (6 bit)
//    cfg_lsb_first 1 = LSB first, 0 = MSB first
//  Per transfer:
//    s_cs_keep     1 = keep cs_n low after this word (multi-word bursts), the
//                  next accepted word continues inside the same chip-select frame
//  DW (compile time) is the maximum word width (<= 32).
//  Transfer: s_valid & s_ready. m_valid pulses for 1 cycle with the received
//  word (right-justified).
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module spi_master #(
    parameter TARGET = "FPGA",
    parameter DW = 32                    // maximum word width
) (
    input  wire          clk,
    input  wire          rst,

    input  wire [15:0]   cfg_div,
    input  wire          cfg_cpol,
    input  wire          cfg_cpha,
    input  wire [5:0]    cfg_bits,
    input  wire          cfg_lsb_first,

    input  wire          s_valid,
    input  wire [DW-1:0] s_data,
    input  wire          s_cs_keep,
    output wire          s_ready,

    output reg           m_valid,
    output reg  [DW-1:0] m_data,

    output reg           sclk,
    output reg           mosi,
    output reg           cs_n,
    input  wire          miso
);
    localparam IDLE = 2'd0, RUN = 2'd1, TAIL = 2'd2;

    reg [1:0]    state;
    reg [15:0]   div, div_r;
    reg [6:0]    e;                      // edge counter 0 .. 2*nb-1
    reg [DW-1:0] tx_sh, rx_sh;
    reg          miso_q;
    reg          cpol_r, cpha_r, lsb_r, keep_r;
    reg [5:0]    nb_r;

    assign s_ready = (state == IDLE);

    wire edge_now    = (div == 0);
    wire leading     = ~e[0];
    wire sample_edge = cpha_r ? ~leading : leading;
    wire [6:0] last_e = {nb_r, 1'b0} - 1'b1;

    wire [DW-1:0] tx_aligned = cfg_lsb_first ? s_data : (s_data << (DW - cfg_bits));
    wire [DW-1:0] rx_mask    = {DW{1'b1}} >> (DW - nb_r);

    always @(posedge clk) miso_q <= miso;

    always @(posedge clk) begin
        m_valid <= 1'b0;
        if (rst) begin
            state <= IDLE; sclk <= cfg_cpol; cs_n <= 1'b1; mosi <= 1'b0;
            div <= 0; div_r <= 16'd2; e <= 0; tx_sh <= 0; rx_sh <= 0; m_data <= 0;
            cpol_r <= 0; cpha_r <= 0; lsb_r <= 0; keep_r <= 0; nb_r <= 6'd8;
        end else case (state)
            IDLE: begin
                if (cs_n) sclk <= cfg_cpol;
                if (s_valid) begin
                    cpol_r <= cfg_cpol; cpha_r <= cfg_cpha; lsb_r <= cfg_lsb_first;
                    nb_r <= cfg_bits; keep_r <= s_cs_keep; div_r <= cfg_div;
                    cs_n  <= 1'b0;
                    if (cs_n) sclk <= cfg_cpol;
                    div   <= cfg_div - 1'b1;
                    e     <= 0;
                    state <= RUN;
                    if (!cfg_cpha) begin
                        mosi  <= cfg_lsb_first ? tx_aligned[0] : tx_aligned[DW-1];
                        tx_sh <= cfg_lsb_first ? (tx_aligned >> 1) : (tx_aligned << 1);
                    end else begin
                        tx_sh <= tx_aligned;
                    end
                end
            end

            RUN: if (edge_now) begin
                div  <= div_r - 1'b1;
                sclk <= ~sclk;
                e    <= e + 1'b1;
                if (sample_edge)
                    rx_sh <= lsb_r ? {miso_q, rx_sh[DW-1:1]} : {rx_sh[DW-2:0], miso_q};
                else begin
                    mosi  <= lsb_r ? tx_sh[0] : tx_sh[DW-1];
                    tx_sh <= lsb_r ? (tx_sh >> 1) : (tx_sh << 1);
                end
                if (e == last_e) state <= TAIL;
            end else
                div <= div - 1'b1;

            TAIL: if (edge_now) begin
                cs_n    <= ~keep_r ? 1'b1 : 1'b0;
                m_data  <= lsb_r ? (rx_sh >> (DW - nb_r)) : (rx_sh & rx_mask);
                m_valid <= 1'b1;
                state   <= IDLE;
            end else
                div <= div - 1'b1;

            default: state <= IDLE;
        endcase
    end
endmodule
