// -----------------------------------------------------------------------------
// rv32i_system : riscv_rv32i + on-chip RAM + one AXI4-Lite peripheral port.
//   addresses with bit 31 = 0 go to the RAM (program starts at 0)
//   addresses with bit 31 = 1 go out on the p_* port (gpio, timer, pwm, ...)
// Instructions are fetched from the RAM only or from the port by the same rule.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module rv32i_system #(
    parameter TARGET    = "FPGA",  // "FPGA" or "ASIC"
    parameter AW        = 12,      // RAM size 2^AW words (12 = 16 KB)
    parameter INIT_FILE = ""
) (
    input  wire        aclk,
    input  wire        aresetn,
    // AXI4-Lite master port for peripherals
    output wire [31:0] p_awaddr,
    output wire        p_awvalid,
    input  wire        p_awready,
    output wire [31:0] p_wdata,
    output wire [3:0]  p_wstrb,
    output wire        p_wvalid,
    input  wire        p_wready,
    input  wire [1:0]  p_bresp,
    input  wire        p_bvalid,
    output wire        p_bready,
    output wire [31:0] p_araddr,
    output wire        p_arvalid,
    input  wire        p_arready,
    input  wire [31:0] p_rdata,
    input  wire [1:0]  p_rresp,
    input  wire        p_rvalid,
    output wire        p_rready,

    output wire        halted,
    output wire [3:0]  halt_cause,
    output wire [31:0] halt_pc,
    output wire [31:0] halt_value,
    output wire        retire_valid,
    output wire [31:0] retire_pc,
    output wire [4:0]  retire_rd,
    output wire [31:0] retire_data
);
    wire [31:0] awaddr, wdata, araddr, rdata, ram_rdata;
    wire [3:0]  wstrb;
    wire [1:0]  bresp, rresp, ram_bresp, ram_rresp;
    wire        awvalid, awready, wvalid, wready, bvalid, bready, arvalid, arready, rvalid, rready;
    wire        ram_awready, ram_wready, ram_bvalid, ram_arready, ram_rvalid;

    // one outstanding access at a time, so the address alone selects the slave
    wire wsel = awaddr[31];
    wire rsel = araddr[31];
    reg  rsel_q, wsel_q;
    always @(posedge aclk) begin
        if (!aresetn) begin rsel_q <= 1'b0; wsel_q <= 1'b0; end
        else begin
            if (arvalid) rsel_q <= rsel;
            if (awvalid) wsel_q <= wsel;
        end
    end

    riscv_rv32i #(.TARGET(TARGET)) u_cpu (
        .aclk(aclk), .aresetn(aresetn),
        .awaddr(awaddr), .awvalid(awvalid), .awready(awready), .wdata(wdata), .wstrb(wstrb),
        .wvalid(wvalid), .wready(wready), .bresp(bresp), .bvalid(bvalid), .bready(bready),
        .araddr(araddr), .arvalid(arvalid), .arready(arready), .rdata(rdata), .rresp(rresp),
        .rvalid(rvalid), .rready(rready), .halted(halted), .halt_cause(halt_cause),
        .halt_pc(halt_pc), .halt_value(halt_value),
        .retire_valid(retire_valid), .retire_pc(retire_pc), .retire_rd(retire_rd), .retire_data(retire_data));

    rv32i_ram #(.TARGET(TARGET), .AW(AW), .INIT_FILE(INIT_FILE)) u_ram (
        .aclk(aclk), .aresetn(aresetn),
        .awaddr(awaddr), .awvalid(awvalid & ~wsel), .awready(ram_awready), .wdata(wdata), .wstrb(wstrb),
        .wvalid(wvalid & ~wsel), .wready(ram_wready), .bresp(ram_bresp), .bvalid(ram_bvalid),
        .bready(bready & ~wsel_q),
        .araddr(araddr), .arvalid(arvalid & ~rsel), .arready(ram_arready), .rdata(ram_rdata),
        .rresp(ram_rresp), .rvalid(ram_rvalid), .rready(rready & ~rsel_q));

    assign p_awaddr  = awaddr;
    assign p_awvalid = awvalid & wsel;
    assign p_wdata   = wdata;
    assign p_wstrb   = wstrb;
    assign p_wvalid  = wvalid & wsel;
    assign p_bready  = bready & wsel_q;
    assign p_araddr  = araddr;
    assign p_arvalid = arvalid & rsel;
    assign p_rready  = rready & rsel_q;

    assign awready = wsel ? p_awready : ram_awready;
    assign wready  = wsel ? p_wready  : ram_wready;
    assign bvalid  = wsel_q ? p_bvalid : ram_bvalid;
    assign bresp   = wsel_q ? p_bresp  : ram_bresp;
    assign arready = rsel ? p_arready : ram_arready;
    assign rvalid  = rsel_q ? p_rvalid : ram_rvalid;
    assign rdata   = rsel_q ? p_rdata  : ram_rdata;
    assign rresp   = rsel_q ? p_rresp  : ram_rresp;
endmodule
