// -----------------------------------------------------------------------------
// usb_fs_phy : USB full-speed (12 Mbit/s) serial interface engine.
//
//  Line side : dp_i/dn_i (asynchronous), dp_o/dn_o/oe for the output drivers.
//  Link side : byte interface with UTMI-style handshake (rx_active, rx_valid,
//              rx_data, rx_error, tx_valid, tx_data, tx_ready, linestate).
//
//  RX: 2-flop synchroniser, digital PLL (re-phased on every D+ edge, samples the
//      middle of the bit), NRZI decode, bit unstuffing, SYNC and EOP detection.
//  TX: waits for two bit times of idle, sends SYNC, bytes (LSB first) with bit
//      stuffing and NRZI, then EOP (2 x SE0, 1 x J).
//
//  clk must be CLKS_PER_BIT x 12 MHz (4 = 48 MHz, 5 = 60 MHz, 25 = 300 MHz).
//  tx_data is taken on the clock edge where tx_valid and tx_ready are both high;
//  dropping tx_valid after that ends the packet.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module usb_fs_phy #(
    parameter TARGET = "FPGA",
    parameter CLKS_PER_BIT = 4           // >= 4
) (
    input  wire       clk,
    input  wire       rst,               // synchronous, active high

    input  wire       dp_i,
    input  wire       dn_i,
    output reg        dp_o,
    output reg        dn_o,
    output reg        oe,                // 1 = drive the bus

    output reg        rx_active,
    output reg        rx_valid,
    output reg  [7:0] rx_data,
    output reg        rx_error,
    input  wire       tx_valid,
    input  wire [7:0] tx_data,
    output wire       tx_ready,
    output wire [1:0] linestate          // [0] = D+, [1] = D-
);
    localparam CW = $clog2(CLKS_PER_BIT);
    localparam [CW-1:0] LAST = CLKS_PER_BIT - 1;
    localparam [CW-1:0] SAMPLE = CLKS_PER_BIT/2 - 1;

    wire [1:0] ls;                       // synchronised {D-, D+}
    cdc_sync #(.TARGET(TARGET), .W(2), .STAGES(2), .INIT(2'b01)) u_sync (.clk(clk), .d({dn_i, dp_i}), .q(ls));
    assign linestate = ls;

    // ---------------- receiver ----------------
    reg          dp_d;
    reg [CW-1:0] pcnt;
    wire         edge_seen = ls[0] ^ dp_d;
    wire         sample    = (pcnt == SAMPLE) && !edge_seen;
    wire         se0       = (ls == 2'b00);

    localparam R_IDLE = 2'd0, R_SYNC = 2'd1, R_DATA = 2'd2, R_EOP = 2'd3;
    reg [1:0] rs;
    reg       prev;                      // previous sampled D+ level (J = 1)
    reg [2:0] zeros, ones, nbit;
    reg [7:0] rsh;
    wire      rbit = (ls[0] == prev);    // NRZI: no transition = 1

    always @(posedge clk) begin
        dp_d <= ls[0];
        if (rst) begin
            pcnt <= 0; rs <= R_IDLE; prev <= 1'b1; zeros <= 0; ones <= 0; nbit <= 0; rsh <= 0;
            rx_active <= 0; rx_valid <= 0; rx_data <= 0; rx_error <= 0;
        end else begin
            if (edge_seen || pcnt == LAST) pcnt <= 0;
            else pcnt <= pcnt + 1'b1;

            rx_valid <= 1'b0;
            rx_error <= 1'b0;
            if (oe) begin                // ignore our own transmission
                rs <= R_IDLE; prev <= 1'b1; rx_active <= 1'b0;
            end else if (sample) begin
                prev <= ls[0];
                case (rs)
                    R_IDLE: if (!se0 && !ls[0]) begin rs <= R_SYNC; zeros <= 3'd1; end
                    R_SYNC: begin
                        if (se0) rs <= R_EOP;
                        else if (!rbit) begin if (zeros != 3'd7) zeros <= zeros + 1'b1; end
                        else if (zeros >= 3'd3) begin
                            rs <= R_DATA; rx_active <= 1'b1; ones <= 3'd1; nbit <= 0;
                        end else rs <= R_IDLE;
                    end
                    R_DATA: begin
                        if (se0) begin
                            rs <= R_EOP;
                            rx_error <= (nbit != 0);
                        end else if (ones == 3'd6) begin
                            ones <= 0;
                            if (rbit) begin rx_error <= 1'b1; rs <= R_EOP; end   // stuffing violation
                        end else begin
                            ones <= rbit ? ones + 1'b1 : 3'd0;
                            rsh  <= {rbit, rsh[7:1]};
                            nbit <= nbit + 1'b1;
                            if (nbit == 3'd7) begin rx_valid <= 1'b1; rx_data <= {rbit, rsh[7:1]}; end
                        end
                    end
                    R_EOP: begin
                        rx_active <= 1'b0;
                        if (!se0 && ls[0]) rs <= R_IDLE;
                    end
                endcase
            end else if (rs == R_EOP && !rx_error) begin
                rx_active <= 1'b0;
            end
        end
    end

    // ---------------- transmitter ----------------
    localparam T_IDLE = 3'd0, T_WAIT = 3'd1, T_SEND = 3'd2, T_SE0 = 3'd3, T_J = 3'd4;
    reg [2:0]    ts;
    reg [CW-1:0] tcnt;
    reg [1:0]    gap;                    // bit times the bus has been idle (saturates at 2)
    reg [CW-1:0] gcnt;
    reg [6:0]    tsh;
    reg [3:0]    left;                   // bits of the current byte still to send
    reg [2:0]    tones;
    reg          level;                  // current D+ level
    reg          se0_2;

    wire tick  = (tcnt == LAST);
    wire stuff = (tones == 3'd6);
    wire need  = (ts == T_SEND) && tick && !stuff && (left == 0);
    assign tx_ready = need && tx_valid;

    wire nbit_val = (left == 0) ? tx_data[0] : tsh[0];

    always @(posedge clk) begin
        if (rst) begin
            ts <= T_IDLE; tcnt <= 0; gap <= 0; gcnt <= 0; tsh <= 0; left <= 0; tones <= 0;
            level <= 1'b1; se0_2 <= 0; dp_o <= 1'b1; dn_o <= 1'b0; oe <= 1'b0;
        end else begin
            tcnt <= (ts == T_IDLE || ts == T_WAIT || tick) ? {CW{1'b0}} : tcnt + 1'b1;

            if (rs != R_IDLE || ls != 2'b01 || oe) begin gap <= 0; gcnt <= 0; end
            else if (gcnt == LAST) begin gcnt <= 0; if (gap != 2'd2) gap <= gap + 1'b1; end
            else gcnt <= gcnt + 1'b1;

            case (ts)
                T_IDLE: if (tx_valid) ts <= T_WAIT;
                T_WAIT: if (gap == 2'd2) begin
                    // first SYNC bit (a 0): J -> K
                    ts <= T_SEND; oe <= 1'b1; level <= 1'b0; dp_o <= 1'b0; dn_o <= 1'b1;
                    tsh <= 7'b1000000; left <= 4'd7; tones <= 0;
                end
                T_SEND: if (tick) begin
                    if (stuff) begin
                        level <= ~level; dp_o <= ~level; dn_o <= level; tones <= 0;
                    end else if (left != 0 || tx_valid) begin
                        if (!nbit_val) begin level <= ~level; dp_o <= ~level; dn_o <= level; tones <= 0; end
                        else tones <= tones + 1'b1;
                        if (left == 0) begin tsh <= tx_data[7:1]; left <= 4'd7; end
                        else begin tsh <= tsh >> 1; left <= left - 1'b1; end
                    end else begin
                        ts <= T_SE0; se0_2 <= 1'b0; dp_o <= 1'b0; dn_o <= 1'b0;
                    end
                end
                T_SE0: if (tick) begin
                    if (se0_2) begin ts <= T_J; dp_o <= 1'b1; dn_o <= 1'b0; level <= 1'b1; end
                    else se0_2 <= 1'b1;
                end
                T_J: if (tick) begin ts <= T_IDLE; oe <= 1'b0; end
                default: ts <= T_IDLE;
            endcase
        end
    end
endmodule
