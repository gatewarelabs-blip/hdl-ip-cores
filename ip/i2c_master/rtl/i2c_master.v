// -----------------------------------------------------------------------------
// i2c_master : byte-oriented I2C master (single master), clock stretching.
//
//  Command interface (cmd_valid & cmd_ready):
//    cmd_start  : generate START / repeated START first
//    cmd_write  : then send `cmd_data`, report slave ACK in rsp_nack (0 = ACK)
//    cmd_read   : then receive a byte; cmd_nack=1 sends NACK (last byte)
//    cmd_stop   : finally generate STOP
//  Flags may be combined (e.g. start+write = address byte, read+stop+nack =
//  last read byte). write and read together are not allowed.
//  When a command is done: rsp_valid pulses with rsp_data (read) / rsp_nack.
//
//  Pins are open-drain: connect  scl = scl_low ? 1'b0 : 1'bz  (or an IOBUF with
//  T = ~scl_low) and feed the pad values back on scl_i / sda_i. External
//  pull-ups required.
//
//  SCL frequency = f_clk / (4 * cfg_prescale), run-time input, cfg_prescale >= 4. Four equal phases
//  per bit: set-up, SCL high (clock-stretch wait), sample, SCL low.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module i2c_master (
    input  wire       clk,
    input  wire       rst,

    input  wire [15:0] cfg_prescale,      // run-time: SCL = f_clk / (4*cfg_prescale), >= 4
                                          // (100 MHz: 125 -> 200 kHz, 250 -> 100 kHz); latched per command

    input  wire       cmd_valid,
    output wire       cmd_ready,
    input  wire       cmd_start,
    input  wire       cmd_write,
    input  wire       cmd_read,
    input  wire       cmd_stop,
    input  wire       cmd_nack,           // for reads: 1 = send NACK
    input  wire [7:0] cmd_data,

    output reg        rsp_valid,
    output reg  [7:0] rsp_data,
    output reg        rsp_nack,           // writes: slave did not ACK

    input  wire       scl_i,
    input  wire       sda_i,
    output wire       scl_low,            // 1 = pull SCL low
    output wire       sda_low             // 1 = pull SDA low
);
    localparam CW = 16;
    reg [15:0]   presc;

    localparam S_IDLE = 2'd0, S_START = 2'd1, S_BITS = 2'd2, S_STOP = 2'd3;

    reg [1:0]    st;
    reg [1:0]    ph;
    reg [CW-1:0] pc;
    reg [3:0]    bit_i;
    reg          held;                    // SCL held low between commands
    reg          f_start, f_wr, f_rd, f_stop, f_nack;
    reg [7:0]    tx_sh, rx_sh;
    reg          sample;

    (* ASYNC_REG = "TRUE" *) reg scl_q1 = 1'b1, scl_q2 = 1'b1, sda_q1 = 1'b1, sda_q2 = 1'b1;
    always @(posedge clk) begin
        scl_q1 <= scl_i; scl_q2 <= scl_q1;
        sda_q1 <= sda_i; sda_q2 <= sda_q1;
    end

    assign cmd_ready = (st == S_IDLE) && !rsp_valid;

    // ---------------- line drivers (function of state/phase) ----------------
    reg l_scl, l_sda;
    reg sda_val;
    always @* begin
        l_scl = 1'b0; l_sda = 1'b0; sda_val = 1'b1;
        case (st)
            S_IDLE:  l_scl = held;
            S_START: case (ph)
                         2'd0: l_scl = 1'b1;
                         2'd3: l_sda = 1'b1;
                         default: ;
                     endcase
            S_BITS: begin
                if (f_wr && bit_i < 8)  sda_val = tx_sh[7];
                if (f_rd && bit_i == 8) sda_val = f_nack;
                l_sda = ~sda_val;
                l_scl = (ph == 2'd0) || (ph == 2'd3);
            end
            S_STOP: case (ph)
                        2'd0: begin l_scl = 1'b1; l_sda = 1'b1; end
                        2'd1,
                        2'd2: l_sda = 1'b1;
                        default: ;
                    endcase
            default: ;
        endcase
    end
    assign scl_low = l_scl;
    assign sda_low = l_sda;

    // ---------------- sequencer ----------------
    task finish(input stopped);
        begin
            st        <= S_IDLE;
            held      <= ~stopped;
            rsp_valid <= 1'b1;
            rsp_data  <= rx_sh;
        end
    endtask

    always @(posedge clk) begin
        rsp_valid <= 1'b0;
        if (rst) begin
            st <= S_IDLE; ph <= 0; pc <= 0; bit_i <= 0; held <= 1'b0; presc <= 16'd4;
            tx_sh <= 0; rx_sh <= 0; sample <= 1'b1; rsp_nack <= 1'b0; rsp_data <= 0;
            f_start <= 0; f_wr <= 0; f_rd <= 0; f_stop <= 0; f_nack <= 0;
        end else case (st)
            S_IDLE: if (cmd_valid && cmd_ready) begin
                f_start <= cmd_start; f_wr <= cmd_write; f_rd <= cmd_read;
                f_stop  <= cmd_stop;  f_nack <= cmd_nack; tx_sh <= cmd_data;
                rx_sh   <= 8'h00; rsp_nack <= 1'b0;
                presc <= cfg_prescale;
                ph <= 0; pc <= cfg_prescale - 1'b1; bit_i <= 0;
                if      (cmd_start)               st <= S_START;
                else if (cmd_write || cmd_read)   st <= S_BITS;
                else if (cmd_stop)                st <= S_STOP;
                else begin rsp_valid <= 1'b1; rsp_data <= 8'h00; end
            end

            default: begin
                if (ph == 2'd1 && !scl_q2) begin
                    // clock stretching: wait until SCL really is high
                end else if (pc != 0) begin
                    pc <= pc - 1'b1;
                end else begin
                    pc <= presc - 1'b1;
                    if (ph == 2'd2) sample <= sda_q2;
                    if (ph != 2'd3) ph <= ph + 1'b1;
                    else begin
                        ph <= 2'd0;
                        case (st)
                            S_START: begin
                                if (f_wr || f_rd) begin st <= S_BITS; bit_i <= 0; end
                                else finish(1'b0);
                            end
                            S_BITS: begin
                                if (bit_i < 8) begin
                                    if (f_rd) rx_sh <= {rx_sh[6:0], sample};
                                    else      tx_sh <= {tx_sh[6:0], 1'b0};
                                    bit_i <= bit_i + 1'b1;
                                end else begin
                                    if (f_wr) rsp_nack <= sample;
                                    if (f_stop) begin st <= S_STOP; end
                                    else finish(1'b0);
                                end
                            end
                            S_STOP: finish(1'b1);
                            default: ;
                        endcase
                    end
                end
            end
        endcase
    end
endmodule
