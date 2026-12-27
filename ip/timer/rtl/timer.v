// -----------------------------------------------------------------------------
// timer : 32-bit up counter with prescaler, periodic / one-shot match and
//         input capture, AXI4-Lite registers.
//   0x00 CTRL     bit0 run, bit1 auto reload, bit2 match irq en, bit3 capture irq en
//   0x04 PRESCALE one count every PRESCALE+1 clocks
//   0x08 PERIOD   match value; a period lasts PERIOD+1 counts
//   0x0C COUNT    current count (writable)
//   0x10 STATUS   bit0 match, bit1 capture (write 1 to clear)
//   0x14 CAPTURE  count at the last rising edge of capture_in (read only)
//   Interval statistics of capture_in, in clocks, independent of PRESCALE:
//   0x18 INTERVAL last gap between rising edges   0x1C INT_MIN   0x20 INT_MAX
//   Writing any of the three restarts the statistics.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module timer #(
    parameter TARGET = "FPGA"      // "FPGA" or "ASIC" 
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
    input  wire          capture_in,
    output reg           tick_out,   // one clock pulse on every match
    output reg           irq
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
        mapped = (i <= 6'd8);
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

    reg        run, auto_r, mie, cie;
    reg [15:0] psc, pcnt;
    reg [31:0] period, count, cap;
    reg [1:0]  stat;
    wire       cap_s;
    reg        cap_d;
    cdc_sync #(.TARGET(TARGET), .W(1), .STAGES(2)) u_sync (.clk(aclk), .d(capture_in), .q(cap_s));

    // ---- interval statistics ----
    reg [31:0] since, ival, imin, imax;
    reg        have_edge, ival_new;
    wire       iclr = wr && (widx >= 6'd6) && (widx <= 6'd8);
    always @(posedge aclk) begin
        if (!aresetn || iclr) begin
            since <= 32'd0; ival <= 32'd0; imin <= 32'hFFFF_FFFF; imax <= 32'd0;
            have_edge <= 1'b0; ival_new <= 1'b0;
        end else begin
            since    <= cedge ? 32'd1 : (since == 32'hFFFF_FFFF ? since : since + 1'b1);
            ival_new <= cedge && have_edge;
            if (cedge) begin
                have_edge <= 1'b1;
                if (have_edge) ival <= since;
            end
            if (ival_new && ival < imin) imin <= ival;      // one clock later: shorter paths
            if (ival_new && ival > imax) imax <= ival;
        end
    end

    wire tick  = run && (pcnt >= psc);
    wire match = tick && (count >= period);
    wire cedge = cap_s & ~cap_d;
    wire [1:0] w1c = (wr && widx == 6'd4 && wstrb[0]) ? wdata[1:0] : 2'b00;

    reg [31:0] rmux;
    always @* begin
        rmux = 32'd0;
        case (ridx)
            6'd0: rmux[3:0]  = {cie, mie, auto_r, run};
            6'd1: rmux[15:0] = psc;
            6'd2: rmux = period;
            6'd3: rmux = count;
            6'd4: rmux[1:0]  = stat;
            6'd5: rmux = cap;
            6'd6: rmux = ival;
            6'd7: rmux = imin;
            6'd8: rmux = imax;
            default: ;
        endcase
    end

    always @(posedge aclk) begin
        cap_d <= cap_s;
        if (!aresetn) begin
            run <= 0; auto_r <= 0; mie <= 0; cie <= 0; psc <= 0; pcnt <= 0;
            period <= 32'hFFFF_FFFF; count <= 0; cap <= 0; stat <= 0; tick_out <= 0; irq <= 0;
        end else begin
            tick_out <= match;
            stat     <= (stat & ~w1c) | {cedge, match};
            irq      <= (stat[0] & mie) | (stat[1] & cie);
            if (cedge) cap <= count;
            if (run) pcnt <= tick ? 16'd0 : pcnt + 1'b1;
            if (tick) count <= match ? 32'd0 : count + 1'b1;
            if (match && !auto_r) run <= 1'b0;                    // one shot
            if (wr) case (widx)                                   // software wins
                6'd0: if (wstrb[0]) begin {cie, mie, auto_r, run} <= wdata[3:0]; pcnt <= 0; end
                6'd1: begin psc <= (psc & ~wmask[15:0]) | (wdata[15:0] & wmask[15:0]); pcnt <= 0; end
                6'd2: period <= (period & ~wmask) | (wdata & wmask);
                6'd3: count  <= (count  & ~wmask) | (wdata & wmask);
                default: ;
            endcase
        end
    end
endmodule
