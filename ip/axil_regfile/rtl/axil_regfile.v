// -----------------------------------------------------------------------------
// axil_regfile : AXI4-Lite slave register bank (32-bit data).
//
//  * NUM_REGS registers at word addresses 0..NUM_REGS-1 (byte addr = 4*n).
//  * Byte-lane write strobes honoured.
//  * RO_MASK[n]=1 -> register n is read-only and reads back reg_in[n*32 +: 32]
//    (status registers). Writes to it are acknowledged (OKAY) and discarded.
//  * Writes/reads outside the range return SLVERR and have no side effects.
//  * Single outstanding transaction per channel; AW and W are accepted
//    together, which keeps the logic to ~1 LUT per register bit.
//  * reg_out exposes all registers flattened for direct hardware use.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module axil_regfile #(
    parameter TARGET = "FPGA",
    parameter NUM_REGS                       = 8,
    parameter AW                             = 5,   // >= 2 + clog2(NUM_REGS)
    parameter [NUM_REGS-1:0]    RO_MASK      = {NUM_REGS{1'b0}},
    parameter [NUM_REGS*32-1:0] RESET_VALUES = {NUM_REGS*32{1'b0}}
) (
    input  wire                  aclk,
    input  wire                  aresetn,

    input  wire [AW-1:0]         awaddr,
    input  wire                  awvalid,
    output wire                  awready,
    input  wire [31:0]           wdata,
    input  wire [3:0]            wstrb,
    input  wire                  wvalid,
    output wire                  wready,
    output reg  [1:0]            bresp,
    output reg                   bvalid,
    input  wire                  bready,

    input  wire [AW-1:0]         araddr,
    input  wire                  arvalid,
    output wire                  arready,
    output reg  [31:0]           rdata,
    output reg  [1:0]            rresp,
    output reg                   rvalid,
    input  wire                  rready,

    output wire [NUM_REGS*32-1:0] reg_out,
    input  wire [NUM_REGS*32-1:0] reg_in
);
    localparam OKAY = 2'b00, SLVERR = 2'b10;

    reg [31:0] regs [0:NUM_REGS-1];

    genvar g;
    generate
        for (g = 0; g < NUM_REGS; g = g + 1) begin : g_out
            assign reg_out[g*32 +: 32] = regs[g];
        end
    endgenerate

    // ---------------- write channel ----------------
    wire         wr_hs  = awvalid & wvalid & ~bvalid;
    assign       awready = wr_hs;
    assign       wready  = wr_hs;

    wire [AW-3:0] widx = awaddr[AW-1:2];
    wire          w_ok = (widx < NUM_REGS);

    integer i, b;
    always @(posedge aclk) begin
        if (!aresetn) begin
            bvalid <= 1'b0;
            bresp  <= OKAY;
            for (i = 0; i < NUM_REGS; i = i + 1)
                regs[i] <= RESET_VALUES[i*32 +: 32];
        end else begin
            if (wr_hs) begin
                bvalid <= 1'b1;
                bresp  <= w_ok ? OKAY : SLVERR;
                if (w_ok && !RO_MASK[widx])
                    for (b = 0; b < 4; b = b + 1)
                        if (wstrb[b]) regs[widx][b*8 +: 8] <= wdata[b*8 +: 8];
            end else if (bvalid && bready)
                bvalid <= 1'b0;
        end
    end

    // ---------------- read channel -----------------
    assign arready = arvalid & ~rvalid;

    wire [AW-3:0] ridx = araddr[AW-1:2];
    wire          r_ok = (ridx < NUM_REGS);

    always @(posedge aclk) begin
        if (!aresetn) begin
            rvalid <= 1'b0;
            rresp  <= OKAY;
            rdata  <= 32'd0;
        end else begin
            if (arready) begin
                rvalid <= 1'b1;
                rresp  <= r_ok ? OKAY : SLVERR;
                rdata  <= !r_ok         ? 32'd0 :
                           RO_MASK[ridx] ? reg_in[ridx*32 +: 32] : regs[ridx];
            end else if (rvalid && rready)
                rvalid <= 1'b0;
        end
    end
endmodule
