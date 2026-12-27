// -----------------------------------------------------------------------------
// watchdog : windowed watchdog timer with AXI4-Lite registers.
//   0x00 CTRL    bit0 enable. Can only be set; only a reset or an expiry clears it
//   0x04 TIMEOUT clocks without a kick before wdt_reset   (locked while enabled)
//   0x08 WINDOW  a kick earlier than this many clocks also fires (0 = no window)
//   0x0C WARN    irq goes high once the count reaches WARN  (locked while enabled)
//   0x10 KICK    write 0xA5A55A5A (all four bytes) to restart the count
//   0x14 STATUS  bit0 last reset was a timeout, bit1 an early kick (write 1 clears)
//   0x18 COUNT   clocks since the last kick (read only)
//   Flight recorder: software notes where it is; a firing watchdog saves it.
//   0x1C CHECKPOINT       any value, write at interesting places
//   0x20 LAST_CHECKPOINT  CHECKPOINT at the last firing          (kept by por_n)
//   0x24 LAST_COUNT       clocks since the last kick at firing   (kept by por_n)
//   0x28 EXPIRIES         number of firings, write clears        (kept by por_n)
// por_n must be a power-on reset only: STATUS and the reset pulse survive aresetn,
// so wdt_reset may safely be part of the system reset that drives aresetn.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module watchdog #(
    parameter TARGET     = "FPGA", // "FPGA" or "ASIC" (no difference in this core)
    parameter RST_CYCLES = 16      // length of the wdt_reset pulse in clocks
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
    input  wire          por_n,      // power-on reset, active low, synchronous
    output reg           wdt_reset,  // active high
    output reg           irq         // early warning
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
        mapped = (i <= 6'd10);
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

    localparam KEY = 32'hA5A5_5A5A;
    reg        en;
    reg [31:0] timeout, window, warn, count;
    reg [1:0]  stat;
    reg [31:0] stretch;
    reg [31:0] mark, last_mark, last_count, expiries;

    wire kick    = wr && widx == 6'd4 && wstrb == 4'hF && wdata == KEY;
    wire early   = en && kick && (count < window);
    wire expired = en && !kick && (count >= timeout);
    wire fire    = early | expired;
    wire [1:0] w1c = (wr && widx == 6'd5 && wstrb[0]) ? wdata[1:0] : 2'b00;

    reg [31:0] rmux;
    always @* begin
        rmux = 32'd0;
        case (ridx)
            6'd0: rmux[0] = en;
            6'd1: rmux = timeout;
            6'd2: rmux = window;
            6'd3: rmux = warn;
            6'd5: rmux[1:0] = stat;
            6'd6: rmux = count;
            6'd7: rmux = mark;
            6'd8: rmux = last_mark;
            6'd9: rmux = last_count;
            6'd10: rmux = expiries;
            default: ;
        endcase
    end

    always @(posedge aclk) begin
        if (!aresetn || !por_n) begin
            en <= 1'b0; timeout <= 32'hFFFF_FFFF; window <= 0; warn <= 32'hFFFF_FFFF;
            count <= 0; irq <= 1'b0;
        end else begin
            count <= (!en || kick || fire) ? 32'd0 : count + 1'b1;
            irq   <= en && !kick && (count >= warn);
            if (wr && widx == 6'd0 && wstrb[0] && wdata[0]) en <= 1'b1;
            if (wr && !en) case (widx)
                6'd1: timeout <= (timeout & ~wmask) | (wdata & wmask);
                6'd2: window  <= (window  & ~wmask) | (wdata & wmask);
                6'd3: warn    <= (warn    & ~wmask) | (wdata & wmask);
                default: ;
            endcase
            if (fire) en <= 1'b0;
        end
    end

    always @(posedge aclk) begin
        if (!aresetn || !por_n)        mark <= 32'd0;
        else if (wr && widx == 6'd7)   mark <= (mark & ~wmask) | (wdata & wmask);
        if (!por_n) begin
            last_mark <= 32'd0; last_count <= 32'd0; expiries <= 32'd0;
        end else if (aresetn && fire) begin
            last_mark <= mark; last_count <= count; expiries <= expiries + 1'b1;
        end else if (wr && widx == 6'd10)
            expiries <= 32'd0;
    end

    always @(posedge aclk) begin
        if (!por_n) begin
            stat <= 0; stretch <= 0; wdt_reset <= 1'b0;
        end else begin
            stat <= (stat & ~w1c) | {aresetn & early, aresetn & expired};
            if (aresetn && fire)    begin wdt_reset <= 1'b1; stretch <= RST_CYCLES - 1; end
            else if (stretch != 0)  stretch <= stretch - 1'b1;
            else                    wdt_reset <= 1'b0;
        end
    end
endmodule
