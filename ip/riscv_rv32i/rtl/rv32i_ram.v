// -----------------------------------------------------------------------------
// rv32i_ram : AXI4-Lite block RAM for riscv_rv32i programs and data.
// INIT_FILE (optional) is a $readmemh file with one 32-bit word per line.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module rv32i_ram #(
    parameter TARGET    = "FPGA",  // "FPGA" or "ASIC" (INIT_FILE is ignored for ASIC)
    parameter AW        = 12,      // address bits in words: 2^AW x 32 bit
    parameter INIT_FILE = ""
) (
    input  wire          aclk,
    input  wire          aresetn,
    input  wire [31:0]   awaddr,
    input  wire          awvalid,
    output wire          awready,
    input  wire [31:0]   wdata,
    input  wire [3:0]    wstrb,
    input  wire          wvalid,
    output wire          wready,
    output wire [1:0]    bresp,
    output reg           bvalid,
    input  wire          bready,
    input  wire [31:0]   araddr,
    input  wire          arvalid,
    output wire          arready,
    output reg  [31:0]   rdata,
    output wire [1:0]    rresp,
    output reg           rvalid,
    input  wire          rready
);
    (* ram_style = "block" *) reg [31:0] mem [0:(1<<AW)-1];

    generate
        if (TARGET != "ASIC") begin : g_init
            initial if (INIT_FILE != "") $readmemh(INIT_FILE, mem);
        end
    endgenerate

    wire wr = awvalid & wvalid & ~bvalid;
    wire rd = arvalid & ~rvalid;
    assign awready = wr;
    assign wready  = wr;
    assign arready = rd;
    assign bresp   = 2'b00;
    assign rresp   = 2'b00;

    wire [AW-1:0] waddr = awaddr[AW+1:2], raddr = araddr[AW+1:2];

    integer i;
    always @(posedge aclk) begin
        if (wr)
            for (i = 0; i < 4; i = i + 1)
                if (wstrb[i]) mem[waddr][i*8 +: 8] <= wdata[i*8 +: 8];
        if (rd) rdata <= mem[raddr];
    end

    always @(posedge aclk) begin
        if (!aresetn) begin
            bvalid <= 1'b0; rvalid <= 1'b0;
        end else begin
            if (wr)          bvalid <= 1'b1;
            else if (bready) bvalid <= 1'b0;
            if (rd)          rvalid <= 1'b1;
            else if (rready) rvalid <= 1'b0;
        end
    end
endmodule
