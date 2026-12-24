// -----------------------------------------------------------------------------
// spi_slave (BASIC) : run-time configurable SPI slave, counterpart of spi_master.
//
//  Everything runs in the system clock domain: sclk, mosi and cs_n are
//  synchronised (2 flops) and sclk edges are detected, so there are no gated or
//  inverted clocks (clean for FPGA and ASIC flows). Requirement: sclk slower
//  than clk/8. Verified in simulation with the supplied master at sclk = clk/16
//  (master cfg_div = 8) and slower; faster ratios are not covered by the test.
//  Leave half an sclk period for tx_data to be updated after rx_valid.
//
//  Configuration (run-time, may change while cs_n is high):
//    cfg_cpol, cfg_cpha  SPI mode;  cfg_bits  word length 2 .. DW;
//    cfg_lsb_first       bit order.
//  Data:
//    rx_valid / rx_data  one pulse per received word (right-justified).
//    tx_data             word shifted out on miso. It is captured at the start
//                        of every word (CPHA = 0: when cs_n falls and after the
//                        last bit of the previous word; CPHA = 1: at the first
//                        sclk edge of the word). Keep it stable and update it
//                        after rx_valid for the next word of a burst.
//    miso_oe             high while selected: drive the pin as
//                        miso_pad = miso_oe ? miso : 1'bz.
//  Words follow each other inside one cs_n frame (bursts) without any extra
//  signalling: bit counting restarts after every word.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module spi_slave #(
    parameter DW = 32                    // maximum word width (<= 32)
) (
    input  wire          clk,
    input  wire          rst,

    input  wire          cfg_cpol,
    input  wire          cfg_cpha,
    input  wire [5:0]    cfg_bits,
    input  wire          cfg_lsb_first,

    input  wire          sclk,
    input  wire          mosi,
    input  wire          cs_n,
    output wire          miso,
    output wire          miso_oe,

    input  wire [DW-1:0] tx_data,
    output reg           rx_valid,
    output reg  [DW-1:0] rx_data
);
    (* ASYNC_REG = "TRUE" *) reg sclk_q1 = 1'b0, sclk_q2 = 1'b0, mosi_q1 = 1'b0, mosi_q2 = 1'b0;
    (* ASYNC_REG = "TRUE" *) reg cs_q1 = 1'b1, cs_q2 = 1'b1;
    reg sclk_q3, cs_q3;

    always @(posedge clk) begin
        sclk_q1 <= sclk;  sclk_q2 <= sclk_q1;  sclk_q3 <= sclk_q2;
        mosi_q1 <= mosi;  mosi_q2 <= mosi_q1;
        cs_q1   <= cs_n;  cs_q2   <= cs_q1;    cs_q3   <= cs_q2;
    end

    wire sel   = ~cs_q2;
    wire lead  = sel && (sclk_q2 != cfg_cpol) && (sclk_q3 == cfg_cpol);
    wire trail = sel && (sclk_q2 == cfg_cpol) && (sclk_q3 != cfg_cpol);
    wire sample_edge = cfg_cpha ? trail : lead;
    wire cs_fall = ~cs_q2 & cs_q3;

    reg [DW-1:0] tsh;
    reg [5:0]    tc, bc;                 // bits launched / sampled in the current word
    reg [DW-1:0] rsh;
    reg          miso_r;

    wire [5:0] nb  = cfg_bits;
    wire [5:0] ti  = cfg_lsb_first ? tc : (nb - 1'b1 - tc);
    wire [5:0] ri  = cfg_lsb_first ? bc : (nb - 1'b1 - bc);

    // CPHA = 1 launches from tx_data directly at the first lead edge of a word
    wire [DW-1:0] src1 = (tc == 6'd0) ? tx_data : tsh;
    wire [5:0]    ti1  = cfg_lsb_first ? tc : (nb - 1'b1 - tc);

    reg [DW-1:0] rtmp;
    always @* begin
        rtmp = (bc == 6'd0) ? {DW{1'b0}} : rsh;
        rtmp[ri] = mosi_q2;
    end

    always @(posedge clk) begin
        rx_valid <= 1'b0;
        if (rst) begin
            tsh <= 0; tc <= 0; bc <= 0; rsh <= 0; miso_r <= 1'b0; rx_data <= 0;
        end else if (cs_q2) begin                       // not selected: word state cleared
            tc <= 0; bc <= 0;
            tsh <= tx_data;
        end else begin
            if (cs_fall) begin tsh <= tx_data; tc <= 0; bc <= 0; end

            if (sample_edge) begin
                rsh <= rtmp;
                if (bc == nb - 1'b1) begin
                    bc <= 0; rx_valid <= 1'b1; rx_data <= rtmp;
                end else bc <= bc + 1'b1;
            end

            if (!cfg_cpha) begin
                if (trail) begin
                    if (tc == nb - 1'b1) begin tsh <= tx_data; tc <= 0; end
                    else tc <= tc + 1'b1;
                end
            end else begin
                if (lead) begin
                    tsh    <= src1;
                    miso_r <= src1[ti1];
                    tc     <= tc + 1'b1;
                end else if (trail && tc == nb) tc <= 0;
            end
        end
    end

    assign miso    = cfg_cpha ? miso_r : tsh[ti];
    assign miso_oe = sel;
endmodule
