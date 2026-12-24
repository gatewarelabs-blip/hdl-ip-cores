// -----------------------------------------------------------------------------
// uart_tx : run-time configurable UART transmitter, valid/ready input.
//
//  Run-time configuration (latched at the start of every frame):
//    cfg_div    clocks per bit  (f_clk / baud, 16 bit, >= 1)
//    cfg_bits   data bits 1 .. DATA_BITS (typ. 5..9)
//    cfg_parity 0 none, 1 odd, 2 even, 3 mark (parity bit forced to 1)
//    cfg_stop2  1 = two stop bits
//  DATA_BITS (compile time) is only the maximum width of s_data.
//  One bit counter + one shift register; s_ready is high when idle.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module uart_tx #(
    parameter TARGET = "FPGA",
    parameter DATA_BITS = 8              // maximum data bits (<= 15)
) (
    input  wire                 clk,
    input  wire                 rst,     // synchronous, active high

    input  wire [15:0]          cfg_div,
    input  wire [3:0]           cfg_bits,
    input  wire [1:0]           cfg_parity,
    input  wire                 cfg_stop2,

    input  wire [DATA_BITS-1:0] s_data,
    input  wire                 s_valid,
    output wire                 s_ready,
    output reg                  txd
);
    localparam IDLE = 3'd0, START = 3'd1, DATA = 3'd2, PAR = 3'd3, STOP = 3'd4;

    reg [2:0]           st;
    reg [15:0]          cnt, div_r;
    reg [3:0]           idx, nb;
    reg [DATA_BITS-1:0] sh;
    reg                 pacc, stop2_r, stop_second;
    reg [1:0]           pm;

    assign s_ready = (st == IDLE);

    always @(posedge clk) begin
        if (rst) begin
            st <= IDLE; txd <= 1'b1; cnt <= 0; idx <= 0; sh <= 0; pacc <= 0;
            div_r <= 16'd1; nb <= 4'd8; pm <= 0; stop2_r <= 0; stop_second <= 0;
        end else if (st == IDLE) begin
            if (s_valid) begin
                sh <= s_data; nb <= cfg_bits; pm <= cfg_parity; stop2_r <= cfg_stop2;
                div_r <= cfg_div; cnt <= cfg_div - 1'b1; pacc <= 1'b0;
                txd <= 1'b0; st <= START;
            end
        end else if (cnt != 0) begin
            cnt <= cnt - 1'b1;
        end else begin
            cnt <= div_r - 1'b1;
            case (st)
                START: begin
                    st <= DATA; idx <= 0;
                    txd <= sh[0]; pacc <= sh[0]; sh <= sh >> 1;
                end
                DATA: begin
                    if (idx == nb - 1) begin
                        if (pm != 0) begin
                            st  <= PAR;
                            txd <= (pm == 2'd1) ? ~pacc : (pm == 2'd2) ? pacc : 1'b1;
                        end else begin
                            st <= STOP; txd <= 1'b1; stop_second <= 1'b0;
                        end
                    end else begin
                        idx <= idx + 1'b1;
                        txd <= sh[0]; pacc <= pacc ^ sh[0]; sh <= sh >> 1;
                    end
                end
                PAR: begin
                    st <= STOP; txd <= 1'b1; stop_second <= 1'b0;
                end
                STOP: begin
                    if (stop2_r && !stop_second) stop_second <= 1'b1;
                    else begin st <= IDLE; txd <= 1'b1; end
                end
                default: st <= IDLE;
            endcase
        end
    end
endmodule
