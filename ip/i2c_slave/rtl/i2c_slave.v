// -----------------------------------------------------------------------------
// i2c_slave (BASIC) : byte-oriented I2C slave, counterpart of i2c_master.
//
//  * 7-bit address, run-time input cfg_addr. Handles START, repeated START,
//    STOP, address match + ACK, master writes (every byte is ACKed) and master
//    reads (the slave stretches SCL while it waits for the next byte).
//  * Runs in the system clock domain (SCL / SDA synchronised and edge detected,
//    no gated clocks). Requirement: f_clk >= 8 * f_SCL. Verified in simulation
//    with the supplied master at SCL = f_clk/16 (its fastest, cfg_prescale = 4)
//    and slower.
//  * Pins are open-drain: connect  scl = scl_low ? 1'b0 : 1'bz  and
//    sda = sda_low ? 1'b0 : 1'bz  and feed the pad values back on scl_i / sda_i.
//
//  User interface (all pulses are one clock):
//    addr_match  the address byte matched; rd_n_wr = 1 for a master read.
//    rx_valid    a byte written by the master, in rx_data.
//    tx_valid /  byte for the master to read. Present it before it is needed
//    tx_data /   (or let the slave stretch SCL until it arrives); keep tx_valid
//    tx_taken    high until tx_taken pulses, then present the next byte.
//    stop        a STOP condition was seen.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module i2c_slave #(parameter TARGET = "FPGA") (
    input  wire       clk,
    input  wire       rst,

    input  wire [6:0] cfg_addr,

    input  wire       scl_i,
    input  wire       sda_i,
    output wire       scl_low,
    output wire       sda_low,

    output reg        addr_match,
    output reg        rd_n_wr,
    output reg        rx_valid,
    output reg  [7:0] rx_data,
    input  wire       tx_valid,
    input  wire [7:0] tx_data,
    output reg        tx_taken,
    output reg        stop
);
    wire scl_q2, sda_q2;
    cdc_sync #(.TARGET(TARGET), .W(2), .STAGES(2), .INIT(2'b11)) u_sync (.clk(clk), .d({sda_i, scl_i}), .q({sda_q2, scl_q2}));
    reg scl_q3, sda_q3;
    generate if (TARGET == "FPGA") begin : g_init
        initial begin scl_q3 = 1'b1; sda_q3 = 1'b1; end
    end endgenerate
    always @(posedge clk) begin scl_q3 <= scl_q2; sda_q3 <= sda_q2; end
    wire scl_s = scl_q2, sda_s = sda_q2;
    wire rise  = scl_q2 & ~scl_q3;
    wire fall  = ~scl_q2 & scl_q3;
    wire start_det = scl_q2 & scl_q3 & sda_q3 & ~sda_q2;
    wire stop_det  = scl_q2 & scl_q3 & ~sda_q3 & sda_q2;

    localparam S_IDLE = 2'd0, S_ADDR = 2'd1, S_RX = 2'd2, S_TX = 2'd3;
    reg [1:0] st;
    reg [3:0] bc;
    reg [7:0] sh;
    reg       ack_pend, nack_seen, sda_l, scl_l, wait_tx, act;

    assign sda_low = sda_l;
    assign scl_low = scl_l;

    wire [7:0] cur = {sh[6:0], sda_s};          // byte including the bit being sampled

    always @(posedge clk) begin
        addr_match <= 1'b0; rx_valid <= 1'b0; tx_taken <= 1'b0; stop <= 1'b0;
        if (rst) begin
            st <= S_IDLE; bc <= 0; sh <= 0; sda_l <= 1'b0; scl_l <= 1'b0;
            ack_pend <= 1'b0; nack_seen <= 1'b0; wait_tx <= 1'b0; rd_n_wr <= 1'b0; rx_data <= 0; act <= 1'b0;
        end else if (start_det) begin
            st <= S_ADDR; bc <= 0; sda_l <= 1'b0; scl_l <= 1'b0; wait_tx <= 1'b0; ack_pend <= 1'b0;
        end else if (stop_det) begin
            if (act) stop <= 1'b1;
            act <= 1'b0; st <= S_IDLE; sda_l <= 1'b0; scl_l <= 1'b0; wait_tx <= 1'b0;
        end else begin
            // a pending master-read byte: stretch SCL until the user supplies it
            if (wait_tx && tx_valid) begin
                sh <= tx_data; tx_taken <= 1'b1; wait_tx <= 1'b0; scl_l <= 1'b0;
                sda_l <= ~tx_data[7]; bc <= 0;
            end

            if (rise) begin
                case (st)
                    S_ADDR, S_RX: if (bc < 4'd8) begin
                        sh <= cur; bc <= bc + 1'b1;
                        if (bc == 4'd7) begin
                            if (st == S_ADDR) begin
                                rd_n_wr <= cur[0];
                                if (cur[7:1] == cfg_addr) begin ack_pend <= 1'b1; addr_match <= 1'b1; act <= 1'b1; end
                                else begin ack_pend <= 1'b0; act <= 1'b0; st <= S_IDLE; end   // not for us
                            end else begin
                                rx_data <= cur; rx_valid <= 1'b1; ack_pend <= 1'b1;
                            end
                        end
                    end else bc <= bc + 1'b1;                       // ACK clock
                    S_TX: begin
                        if (bc < 4'd8) bc <= bc + 1'b1;
                        else if (bc == 4'd9) begin nack_seen <= sda_s; bc <= bc + 1'b1; end
                        else bc <= bc + 1'b1;
                    end
                    default: ;
                endcase
            end

            if (fall) begin
                case (st)
                    S_ADDR, S_RX: begin
                        if (bc == 4'd8) begin sda_l <= ack_pend; bc <= 4'd9; end       // drive ACK
                        else if (bc == 4'd10) begin
                            sda_l <= 1'b0; bc <= 0;
                            if (st == S_ADDR) begin
                                if (rd_n_wr) begin
                                    st <= S_TX;
                                    if (tx_valid) begin sh <= tx_data; tx_taken <= 1'b1; sda_l <= ~tx_data[7]; end
                                    else begin wait_tx <= 1'b1; scl_l <= 1'b1; end
                                end else st <= S_RX;
                            end
                        end
                    end
                    S_TX: begin
                        if (bc >= 4'd1 && bc <= 4'd7) sda_l <= ~sh[3'd7 - bc[2:0]];     // next data bit
                        else if (bc == 4'd8) begin sda_l <= 1'b0; bc <= 4'd9; end       // release for master ACK
                        else if (bc == 4'd10) begin
                            sda_l <= 1'b0; bc <= 0;
                            if (nack_seen) st <= S_IDLE;
                            else if (tx_valid) begin sh <= tx_data; tx_taken <= 1'b1; sda_l <= ~tx_data[7]; end
                            else begin wait_tx <= 1'b1; scl_l <= 1'b1; end
                        end
                    end
                    default: ;
                endcase
            end
        end
    end
endmodule
