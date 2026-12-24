// -----------------------------------------------------------------------------
// sram_ctrl : controller for asynchronous SRAM (e.g. IS61WV / CY7C10xx class,
//             8/16/32-bit wide, separate CE#, OE#, WE#, byte enables BE#).
//
//  User side (simple request/response):
//    req_valid & req_ready  -> request accepted (req_ready is high only when idle)
//    req_we, req_addr, req_wdata, req_be (byte enables, 1 = write that byte)
//    resp_valid + resp_rdata: pulses once per READ, in the cycle that starts T_RD clock
//    edges after the edge that accepted the request.
//    A write completes silently; req_ready tells you when the next request can go.
//
//  SRAM side: all outputs are registered (glitch-free). dq is split into
//    sram_dq_o / sram_dq_oe / sram_dq_i for the I/O pad (sram_dq = oe ? o : 'Z).
//
//  Timing parameters are numbers of controller clocks, each >= 1. Choose them from the
//  SRAM datasheet and the clock period Tclk:
//    T_RD  >= ceil(tAA / Tclk)       read: address stable to data sampled (tAA / tOE-limited)
//    T_AS  >= ceil(tSA / Tclk)       write: address setup before WE# falls
//    T_WP  >= ceil(tPWE / Tclk)      write: WE# low pulse (also covers tSD data setup)
//    T_WH  >= ceil(max(tHA, tHD) / Tclk)  hold of address and data after WE# rises
//  Read cycle time  = T_RD + 1 clocks. Write cycle time = T_AS + T_WP + T_WH + 1 clocks.
//
//  A planned ADVANCED edition would add an AXI4-Lite and AXI4 front end, pipelined back-to-back
//  accesses for synchronous (ZBT/NoBL) SRAM, run-time programmable wait states
//  and ECC.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module sram_ctrl #(
    parameter TARGET = "FPGA",
    parameter AW   = 18,
    parameter DW   = 16,
    parameter T_RD = 2,
    parameter T_AS = 1,
    parameter T_WP = 2,
    parameter T_WH = 1
) (
    input  wire                 clk,
    input  wire                 rst,

    input  wire                 req_valid,
    output wire                 req_ready,
    input  wire                 req_we,
    input  wire [AW-1:0]        req_addr,
    input  wire [DW-1:0]        req_wdata,
    input  wire [DW/8-1:0]      req_be,

    output reg                  resp_valid,
    output reg  [DW-1:0]        resp_rdata,

    output reg  [AW-1:0]        sram_addr,
    output reg  [DW-1:0]        sram_dq_o,
    output reg                  sram_dq_oe,
    input  wire [DW-1:0]        sram_dq_i,
    output reg                  sram_ce_n,
    output reg                  sram_oe_n,
    output reg                  sram_we_n,
    output reg  [DW/8-1:0]      sram_be_n
);
    localparam IDLE = 3'd0, RD = 3'd1, WAS = 3'd2, WWP = 3'd3, WWH = 3'd4;
    reg [2:0]  st;
    reg [15:0] cnt;

    assign req_ready = (st == IDLE) & ~rst;

    always @(posedge clk) begin
        resp_valid <= 1'b0;
        if (rst) begin
            st <= IDLE; cnt <= 0;
            sram_ce_n <= 1'b1; sram_oe_n <= 1'b1; sram_we_n <= 1'b1; sram_be_n <= {(DW/8){1'b1}};
            sram_dq_oe <= 1'b0; sram_addr <= 0; sram_dq_o <= 0; resp_rdata <= 0;
        end else begin
            case (st)
                IDLE: if (req_valid) begin
                    sram_addr <= req_addr; sram_ce_n <= 1'b0; cnt <= 0;
                    if (req_we) begin
                        sram_dq_o <= req_wdata; sram_dq_oe <= 1'b1; sram_oe_n <= 1'b1;
                        sram_be_n <= ~req_be; sram_we_n <= 1'b1; st <= WAS;
                    end else begin
                        sram_dq_oe <= 1'b0; sram_oe_n <= 1'b0; sram_be_n <= {(DW/8){1'b0}};
                        sram_we_n <= 1'b1; st <= RD;
                    end
                end
                RD: begin
                    if (cnt == T_RD - 1) begin
                        resp_rdata <= sram_dq_i; resp_valid <= 1'b1;
                        sram_ce_n <= 1'b1; sram_oe_n <= 1'b1; st <= IDLE;
                    end else cnt <= cnt + 1'b1;
                end
                WAS: begin
                    if (cnt == T_AS - 1) begin sram_we_n <= 1'b0; cnt <= 0; st <= WWP; end
                    else cnt <= cnt + 1'b1;
                end
                WWP: begin
                    if (cnt == T_WP - 1) begin sram_we_n <= 1'b1; cnt <= 0; st <= WWH; end
                    else cnt <= cnt + 1'b1;
                end
                WWH: begin
                    if (cnt == T_WH - 1) begin
                        sram_ce_n <= 1'b1; sram_dq_oe <= 1'b0; sram_be_n <= {(DW/8){1'b1}}; st <= IDLE;
                    end else cnt <= cnt + 1'b1;
                end
                default: st <= IDLE;
            endcase
        end
    end
endmodule
