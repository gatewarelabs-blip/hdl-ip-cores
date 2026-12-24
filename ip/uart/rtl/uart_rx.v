// -----------------------------------------------------------------------------
// uart_rx : run-time configurable UART receiver.
//
//  Run-time configuration (latched at each start bit):
//    cfg_div    clocks per bit (>= 2)
//    cfg_bits   data bits 1 .. DATA_BITS
//    cfg_parity 0 none, 1 odd, 2 even, 3 mark
//  (cfg_stop2 is not needed: the receiver validates the first stop bit and is
//   ready for the next start bit half a bit later; a second stop bit is just idle.)
//
//  rxd is double-registered, the start bit is verified at its mid-point (glitch
//  rejection), every bit is sampled at its centre. m_valid is a 1-cycle pulse;
//  m_data (right-justified) / frame_err / parity_err are valid with it.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module uart_rx #(
    parameter TARGET = "FPGA",
    parameter DATA_BITS = 8              // maximum data bits (<= 15)
) (
    input  wire                     clk,
    input  wire                     rst,

    input  wire [15:0]              cfg_div,
    input  wire [3:0]               cfg_bits,
    input  wire [1:0]               cfg_parity,

    input  wire                     rxd,
    output reg  [DATA_BITS-1:0]     m_data,
    output reg                      m_valid,
    output reg                      frame_err,
    output reg                      parity_err
);
    localparam S_IDLE = 3'd0, S_START = 3'd1, S_DATA = 3'd2, S_PAR = 3'd3, S_STOP = 3'd4;

    wire rx_q2;
    cdc_sync #(.TARGET(TARGET), .W(1), .STAGES(2), .INIT(1'b1)) u_sync (.clk(clk), .d(rxd), .q(rx_q2));
    reg [2:0]           state;
    reg [15:0]          cnt, div_r;
    reg [3:0]           idx, nb;
    reg [1:0]           pm;
    reg [DATA_BITS-1:0] sh;
    reg                 pacc, perr;

    always @(posedge clk) begin
        m_valid <= 1'b0;
        if (rst) begin
            state <= S_IDLE; cnt <= 0; idx <= 0; sh <= 0; m_data <= 0;
            frame_err <= 1'b0; parity_err <= 1'b0; div_r <= 16'd2; nb <= 4'd8; pm <= 0;
            pacc <= 0; perr <= 0;
        end else case (state)
            S_IDLE: if (!rx_q2) begin
                div_r <= cfg_div; nb <= cfg_bits; pm <= cfg_parity;
                cnt   <= (cfg_div >> 1) - 1'b1;
                pacc  <= 1'b0; perr <= 1'b0;
                state <= S_START;
            end

            S_START: if (cnt == 0) begin
                if (!rx_q2) begin
                    cnt <= div_r - 1'b1; idx <= 0; state <= S_DATA;
                end else state <= S_IDLE;                 // glitch
            end else cnt <= cnt - 1'b1;

            S_DATA: if (cnt == 0) begin
                sh   <= {rx_q2, sh[DATA_BITS-1:1]};       // LSB first
                pacc <= pacc ^ rx_q2;
                cnt  <= div_r - 1'b1;
                if (idx == nb - 1) state <= (pm != 0) ? S_PAR : S_STOP;
                else idx <= idx + 1'b1;
            end else cnt <= cnt - 1'b1;

            S_PAR: if (cnt == 0) begin
                perr  <= (pm == 2'd1) ? (rx_q2 != ~pacc) :
                         (pm == 2'd2) ? (rx_q2 != pacc)  : (rx_q2 != 1'b1);
                cnt   <= div_r - 1'b1;
                state <= S_STOP;
            end else cnt <= cnt - 1'b1;

            S_STOP: if (cnt == 0) begin
                m_data     <= sh >> (DATA_BITS - nb);
                m_valid    <= 1'b1;
                frame_err  <= ~rx_q2;
                parity_err <= perr;
                state      <= S_IDLE;
            end else cnt <= cnt - 1'b1;

            default: state <= S_IDLE;
        endcase
    end
endmodule
