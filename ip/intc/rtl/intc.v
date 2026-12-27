// -----------------------------------------------------------------------------
// intc : interrupt controller, up to 32 sources, fixed priority (0 = highest).
//   0x00 ENABLE  0x04 PENDING (write 1 clears edge / software bits)
//   0x08 EDGE    bit n: 1 = rising edge, 0 = high level   0x0C RAW (read only)
//   0x10 CLAIM   number+1 of the highest priority enabled pending source, 0 = none
//   0x14 SOFT    write 1 to raise a pending bit from software
//   0x18 OVERRUN edge source got a new edge while still pending, so one event
//                was merged into the other (write 1 to clear)
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module intc #(
    parameter TARGET = "FPGA",     // "FPGA" or "ASIC"
    parameter N      = 8           // 1 .. 32 interrupt sources
) (
    input  wire          aclk,
    input  wire          aresetn,
    // AXI4-Lite slave (32-bit data)
    input  wire [7:0]    awaddr,
    input  wire          awvalid,
    output wire          awready,
    input  wire [31:0]   wdata,
    input  wire [3:0]    wstrb,
    input  wire          wvalid,
    output wire          wready,
    output reg  [1:0]    bresp,
    output reg           bvalid,
    input  wire          bready,
    input  wire [7:0]    araddr,
    input  wire          arvalid,
    output wire          arready,
    output reg  [31:0]   rdata,
    output reg  [1:0]    rresp,
    output reg           rvalid,
    input  wire          rready,
    input  wire [N-1:0]  irq_in,     // may be asynchronous
    output reg           irq_out
);

    // ---- AXI4-Lite front end: one write and one read outstanding ----
    wire        wr    = awvalid & wvalid & ~bvalid;
    wire        rd    = arvalid & ~rvalid;
    wire [5:0]  widx  = awaddr[7:2];
    wire [5:0]  ridx  = araddr[7:2];
    wire [31:0] wmask = {{8{wstrb[3]}}, {8{wstrb[2]}}, {8{wstrb[1]}}, {8{wstrb[0]}}};
    assign awready = wr;
    assign wready  = wr;
    assign arready = rd;

    function mapped;
        input [5:0] i;
        mapped = (i <= 6'd6);
    endfunction

    always @(posedge aclk) begin
        if (!aresetn) begin
            bvalid <= 1'b0; bresp <= 2'b00;
            rvalid <= 1'b0; rresp <= 2'b00; rdata <= 32'd0;
        end else begin
            if (wr) begin bvalid <= 1'b1; bresp <= mapped(widx) ? 2'b00 : 2'b10; end
            else if (bready) bvalid <= 1'b0;
            if (rd) begin rvalid <= 1'b1; rresp <= mapped(ridx) ? 2'b00 : 2'b10; rdata <= rmux; end
            else if (rready) rvalid <= 1'b0;
        end
    end

    reg  [N-1:0] enable, edge_m, latched, prev;
    wire [N-1:0] in_s;
    cdc_sync #(.TARGET(TARGET), .W(N), .STAGES(2)) u_sync (.clk(aclk), .d(irq_in), .q(in_s));

    wire [N-1:0] wd = wdata[N-1:0], wm = wmask[N-1:0];
    wire [N-1:0] w1c  = (wr && widx == 6'd1) ? (wd & wm) : {N{1'b0}};
    wire [N-1:0] sw_set = (wr && widx == 6'd5) ? (wd & wm) : {N{1'b0}};
    wire [N-1:0] rise = in_s & ~prev & edge_m;
    wire [N-1:0] pending = latched | (in_s & ~edge_m);
    wire [N-1:0] active  = pending & enable;

    reg  [N-1:0] overrun;
    wire [N-1:0] ov_clr = (wr && widx == 6'd6) ? (wd & wm) : {N{1'b0}};

    reg [5:0] claim;
    integer k;
    always @* begin
        claim = 6'd0;
        for (k = N - 1; k >= 0; k = k - 1)
            if (active[k]) claim = k + 1;
    end

    reg [31:0] rmux;
    always @* begin
        rmux = 32'd0;
        case (ridx)
            6'd0: rmux[N-1:0] = enable;
            6'd1: rmux[N-1:0] = pending;
            6'd2: rmux[N-1:0] = edge_m;
            6'd3: rmux[N-1:0] = in_s;
            6'd4: rmux[5:0]   = claim;
            6'd6: rmux[N-1:0] = overrun;
            default: ;
        endcase
    end

    always @(posedge aclk) begin
        prev <= in_s;
        if (!aresetn) begin
            enable <= 0; edge_m <= 0; latched <= 0; overrun <= 0; irq_out <= 1'b0;
        end else begin
            latched <= (latched & ~w1c) | rise | sw_set;
            irq_out <= |active;
            overrun <= (overrun & ~ov_clr) | (rise & latched & ~w1c);
            if (wr && widx == 6'd0) enable <= (enable & ~wm) | (wd & wm);
            if (wr && widx == 6'd2) edge_m <= (edge_m & ~wm) | (wd & wm);
        end
    end
endmodule
