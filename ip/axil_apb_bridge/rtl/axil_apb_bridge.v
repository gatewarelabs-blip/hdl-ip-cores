// -----------------------------------------------------------------------------
// axil_apb_bridge : AXI4-Lite slave -> AMBA APB4 master bridge (single APB slave
//                   port; put an APB decoder/mux behind it for several slaves).
//
//  * One transaction at a time. A write needs both AW and W (accepted together);
//    reads and writes are served alternately so neither starves the other.
//  * APB4: psel / penable / pwrite / paddr / pwdata / pstrb / pready / prdata /
//    pslverr, standard 2-phase access (SETUP then ACCESS, ACCESS held until pready).
//    pprot is tied to 3'b000.
//  * pslverr is returned as SLVERR (2'b10) on the AXI response channel.
//  * Reads of a failed access return the data the slave drove.
//  * Registered APB outputs, so APB timing is easy; latency from AXI request to
//    psel is 1 clock, to the AXI response 1 clock after pready.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module axil_apb_bridge #(
    parameter TARGET = "FPGA",
    parameter AW = 16,
    parameter DW = 32
) (
    input  wire                 aclk,
    input  wire                 aresetn,

    // AXI4-Lite slave
    input  wire [AW-1:0]        awaddr,
    input  wire                 awvalid,
    output wire                 awready,
    input  wire [DW-1:0]        wdata,
    input  wire [DW/8-1:0]      wstrb,
    input  wire                 wvalid,
    output wire                 wready,
    output reg  [1:0]           bresp,
    output reg                  bvalid,
    input  wire                 bready,
    input  wire [AW-1:0]        araddr,
    input  wire                 arvalid,
    output wire                 arready,
    output reg  [DW-1:0]        rdata,
    output reg  [1:0]           rresp,
    output reg                  rvalid,
    input  wire                 rready,

    // APB4 master
    output reg  [AW-1:0]        paddr,
    output reg                  psel,
    output reg                  penable,
    output reg                  pwrite,
    output reg  [DW-1:0]        pwdata,
    output reg  [DW/8-1:0]      pstrb,
    output wire [2:0]           pprot,
    input  wire                 pready,
    input  wire [DW-1:0]        prdata,
    input  wire                 pslverr
);
    assign pprot = 3'b000;

    localparam IDLE = 2'd0, SETUP = 2'd1, ACCESS = 2'd2, RESP = 2'd3;
    reg [1:0] st;
    reg       last_was_read;                       // fairness

    wire wr_req = awvalid & wvalid;
    wire rd_req = arvalid;
    wire pick_wr = wr_req & (~rd_req | last_was_read);
    wire pick_rd = rd_req & (~wr_req | ~last_was_read);

    assign awready = (st == IDLE) & pick_wr;
    assign wready  = (st == IDLE) & pick_wr;
    assign arready = (st == IDLE) & pick_rd & ~pick_wr;

    always @(posedge aclk) begin
        if (!aresetn) begin
            st <= IDLE; psel <= 1'b0; penable <= 1'b0; pwrite <= 1'b0;
            paddr <= 0; pwdata <= 0; pstrb <= 0;
            bvalid <= 1'b0; bresp <= 2'b00; rvalid <= 1'b0; rresp <= 2'b00; rdata <= 0;
            last_was_read <= 1'b0;
        end else begin
            case (st)
                IDLE: begin
                    if (pick_wr) begin
                        paddr <= awaddr; pwdata <= wdata; pstrb <= wstrb; pwrite <= 1'b1;
                        psel <= 1'b1; st <= SETUP; last_was_read <= 1'b0;
                    end else if (pick_rd) begin
                        paddr <= araddr; pwrite <= 1'b0; pstrb <= {(DW/8){1'b0}};
                        psel <= 1'b1; st <= SETUP; last_was_read <= 1'b1;
                    end
                end
                SETUP: begin
                    penable <= 1'b1; st <= ACCESS;
                end
                ACCESS: begin
                    if (pready) begin
                        psel <= 1'b0; penable <= 1'b0; st <= RESP;
                        if (pwrite) begin
                            bvalid <= 1'b1; bresp <= pslverr ? 2'b10 : 2'b00;
                        end else begin
                            rvalid <= 1'b1; rresp <= pslverr ? 2'b10 : 2'b00; rdata <= prdata;
                        end
                    end
                end
                RESP: begin
                    if (bvalid & bready) begin bvalid <= 1'b0; st <= IDLE; end
                    if (rvalid & rready) begin rvalid <= 1'b0; st <= IDLE; end
                end
            endcase
        end
    end
endmodule
