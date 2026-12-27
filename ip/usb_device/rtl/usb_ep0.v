// -----------------------------------------------------------------------------
// usb_ep0 : control endpoint - standard requests needed for enumeration, with
// descriptors built from parameters.
//
//  Supported: GET_DESCRIPTOR (device, configuration), SET_ADDRESS,
//  SET/GET_CONFIGURATION, GET_STATUS, CLEAR/SET_FEATURE(ENDPOINT_HALT),
//  GET/SET_INTERFACE. Every other request is answered with STALL.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module usb_ep0 #(
    parameter TARGET = "FPGA",
    parameter [15:0] VID = 16'h0000,
    parameter [15:0] PID = 16'h0000,
    parameter [15:0] BCD_DEVICE = 16'h0100,
    parameter EP0_MPS = 64,              // 8, 16, 32 or 64
    parameter BULK_MPS = 64,             // 8, 16, 32 or 64
    parameter SELF_POWERED = 0,
    parameter MAX_POWER_MA = 100
) (
    input  wire       clk,
    input  wire       rst,               // also asserted during a USB bus reset

    // from the transaction layer
    input  wire       setup_valid,       // pulse: a good 8-byte SETUP was ACKed
    input  wire [63:0] setup,            // byte 0 in bits 7:0
    input  wire       in_start,          // pulse: a data packet is about to be sent
    input  wire       in_ack,            // pulse: the host acknowledged it
    input  wire       halt_in,           // halt state of the bulk endpoints
    input  wire       halt_out,

    output reg        stall,             // answer EP0 IN/OUT with STALL
    output wire       in_ready,          // something to send (data or status ZLP)
    output reg        in_toggle,
    output wire       pl_valid,
    output reg  [7:0] pl_data,
    input  wire       pl_ready,
    input  wire       out_status,        // pulse: status OUT received

    output reg  [6:0] address,
    output reg        configured,
    output reg        set_halt_in,
    output reg        set_halt_out,
    output reg        clr_halt_in,       // also resets the data toggle
    output reg        clr_halt_out
);
    localparam ST_IDLE = 2'd0, ST_DIN = 2'd1, ST_STAT_OUT = 2'd2, ST_STAT_IN = 2'd3;
    localparam SEL_DEV = 3'd0, SEL_CFG = 3'd1, SEL_STATUS = 3'd2, SEL_ONE = 3'd3;
    localparam [6:0] MPS0 = EP0_MPS;

    reg [1:0] st;
    reg [2:0] sel;
    reg [6:0] len, pos, idx;             // response length, acknowledged, being sent
    reg       full_len;                  // len == wLength
    reg [7:0] one_byte;                  // payload of short answers
    reg       set_addr_p, set_cfg_p, set_if_p;
    reg [6:0] addr_p;
    reg       cfg_p;

    wire [6:0] sent = idx - pos;

    assign in_ready = (st == ST_DIN) || (st == ST_STAT_IN);
    assign pl_valid = (st == ST_DIN) && (idx < len) && (sent < MPS0);

    // ---- descriptor ROM ----
    localparam [7:0] POWER = MAX_POWER_MA / 2;
    localparam [7:0] ATTR  = SELF_POWERED ? 8'hC0 : 8'h80;
    localparam [7:0] B_MPS = BULK_MPS;
    localparam [7:0] E_MPS = EP0_MPS;

    function [7:0] rom(input [2:0] s, input [6:0] i, input [7:0] one);
        case (s)
            SEL_DEV: case (i)
                7'd0: rom = 8'd18;          7'd1: rom = 8'd1;
                7'd2: rom = 8'h00;          7'd3: rom = 8'h02;
                7'd7: rom = E_MPS;
                7'd8: rom = VID[7:0];       7'd9: rom = VID[15:8];
                7'd10: rom = PID[7:0];      7'd11: rom = PID[15:8];
                7'd12: rom = BCD_DEVICE[7:0]; 7'd13: rom = BCD_DEVICE[15:8];
                7'd17: rom = 8'd1;
                default: rom = 8'h00;
            endcase
            SEL_CFG: case (i)
                // configuration
                7'd0: rom = 8'd9;   7'd1: rom = 8'd2;   7'd2: rom = 8'd32;
                7'd4: rom = 8'd1;   7'd5: rom = 8'd1;   7'd7: rom = ATTR;  7'd8: rom = POWER;
                // interface 0, vendor class, two endpoints
                7'd9: rom = 8'd9;   7'd10: rom = 8'd4;  7'd13: rom = 8'd2;  7'd14: rom = 8'hFF;
                // endpoint 1 OUT, bulk
                7'd18: rom = 8'd7;  7'd19: rom = 8'd5;  7'd20: rom = 8'h01; 7'd21: rom = 8'h02; 7'd22: rom = B_MPS;
                // endpoint 1 IN, bulk
                7'd25: rom = 8'd7;  7'd26: rom = 8'd5;  7'd27: rom = 8'h81; 7'd28: rom = 8'h02; 7'd29: rom = B_MPS;
                default: rom = 8'h00;
            endcase
            SEL_STATUS: rom = (i == 0) ? one : 8'h00;
            default:    rom = one;
        endcase
    endfunction

    wire [6:0] idx_next = (pl_valid && pl_ready) ? idx + 1'b1 : (in_start ? pos : idx);
    always @(posedge clk) pl_data <= rom(sel, idx_next, one_byte);

    // ---- request decode ----
    wire [7:0]  bm     = setup[7:0];
    wire [7:0]  breq   = setup[15:8];
    wire [15:0] wvalue = setup[31:16];
    wire [15:0] windex = setup[47:32];
    wire [15:0] wlen   = setup[63:48];

    wire ep_is_ctl = (windex[6:0] == 7'd0) && (windex[15:8] == 0);
    wire ep_is_in  = configured && windex == 16'h0081;
    wire ep_is_out = configured && windex == 16'h0001;

    reg       d_ok, d_in;                // request accepted / has IN data stage
    reg [2:0] d_sel;
    reg [6:0] d_len;
    reg [7:0] d_one;

    always @(*) begin
        d_ok = 1'b0; d_in = 1'b0; d_sel = SEL_ONE; d_len = 7'd0; d_one = 8'd0;
        case ({bm, breq})
            16'h8006: if (wvalue == 16'h0100) begin d_ok = 1; d_in = 1; d_sel = SEL_DEV; d_len = 7'd18; end
                      else if (wvalue == 16'h0200) begin d_ok = 1; d_in = 1; d_sel = SEL_CFG; d_len = 7'd32; end
            16'h0005: d_ok = (wvalue[15:7] == 0) && !configured;
            16'h0009: d_ok = (wvalue[15:1] == 0);
            16'h8008: begin d_ok = 1; d_in = 1; d_len = 7'd1; d_one = {7'd0, configured}; end
            16'h8000: begin d_ok = 1; d_in = 1; d_sel = SEL_STATUS; d_len = 7'd2; d_one = SELF_POWERED ? 8'd1 : 8'd0; end
            16'h8100: if (configured && windex == 0) begin d_ok = 1; d_in = 1; d_sel = SEL_STATUS; d_len = 7'd2; end
            16'h8200: if (ep_is_ctl || ep_is_in || ep_is_out) begin
                          d_ok = 1; d_in = 1; d_sel = SEL_STATUS; d_len = 7'd2;
                          d_one = {7'd0, (ep_is_in && halt_in) || (ep_is_out && halt_out)};
                      end
            16'h0201, 16'h0203: d_ok = (wvalue == 0) && (ep_is_ctl || ep_is_in || ep_is_out);
            16'h810A: if (configured && windex == 0) begin d_ok = 1; d_in = 1; d_len = 7'd1; end
            16'h010B: d_ok = configured && windex == 0 && wvalue == 0;
            default: d_ok = 1'b0;
        endcase
        // host-to-device requests with a data stage are not supported
        if (!bm[7] && wlen != 0) d_ok = 1'b0;
    end

    always @(posedge clk) begin
        set_halt_in <= 0; set_halt_out <= 0; clr_halt_in <= 0; clr_halt_out <= 0;
        if (rst) begin
            st <= ST_IDLE; sel <= 0; len <= 0; pos <= 0; idx <= 0; full_len <= 0; one_byte <= 0;
            stall <= 0; in_toggle <= 0; address <= 0; configured <= 0;
            set_addr_p <= 0; set_cfg_p <= 0; set_if_p <= 0; addr_p <= 0; cfg_p <= 0;
        end else begin
            idx <= idx_next;
            if (setup_valid) begin
                in_toggle <= 1'b1; pos <= 0; idx <= 0;
                set_addr_p <= 0; set_cfg_p <= 0; set_if_p <= 0;
                sel <= d_sel; one_byte <= d_one;
                stall <= !d_ok;
                if (!d_ok) st <= ST_IDLE;
                else if (d_in && wlen != 0) begin
                    st <= ST_DIN;
                    full_len <= (wlen <= {9'd0, d_len});
                    len <= (wlen <= {9'd0, d_len}) ? wlen[6:0] : d_len;
                end else begin
                    st <= ST_STAT_IN;
                    case ({bm, breq})
                        16'h0005: begin set_addr_p <= 1'b1; addr_p <= wvalue[6:0]; end
                        16'h0009: begin set_cfg_p <= 1'b1; cfg_p <= wvalue[0]; end
                        16'h010B: set_if_p <= 1'b1;
                        16'h0201: begin clr_halt_in <= ep_is_in; clr_halt_out <= ep_is_out; end
                        16'h0203: begin set_halt_in <= ep_is_in; set_halt_out <= ep_is_out; end
                        default: ;
                    endcase
                end
            end else if (in_ack) begin
                if (st == ST_DIN) begin
                    pos <= idx; in_toggle <= ~in_toggle;
                    if (sent < MPS0 || (full_len && idx == len)) st <= ST_STAT_OUT;
                end else if (st == ST_STAT_IN) begin
                    st <= ST_IDLE;
                    if (set_addr_p) address <= addr_p;
                    if (set_cfg_p) configured <= cfg_p;
                    if (set_cfg_p || set_if_p) begin clr_halt_in <= 1'b1; clr_halt_out <= 1'b1; end
                end
            end else if (out_status && (st == ST_DIN || st == ST_STAT_OUT)) begin
                st <= ST_IDLE;
            end
        end
    end
endmodule
