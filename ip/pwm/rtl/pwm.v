// -----------------------------------------------------------------------------
// pwm : multi-channel pulse width modulator with AXI4-Lite registers.
//   0x00 CTRL     bit0 enable, bit1 centre aligned
//   0x04 PRESCALE one counter step every PRESCALE+1 clocks
//   0x08 PERIOD   steps per period (edge aligned) or per half period (centre)
//   0x0C POLARITY bit n = 1 inverts channel n
//   0x10 + 4n     DUTY of channel n, in steps (>= PERIOD means always active)
//   0x30 + 4n     FRAC of channel n, sixteenths of a step: FRAC of every 16
//                 periods get one extra step, so the average duty is
//                 DUTY + FRAC/16 (4 more bits of resolution at the same frequency)
// PERIOD and DUTY are taken over only at the start of a period (no glitches).
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module pwm #(
    parameter TARGET   = "FPGA",   // "FPGA" or "ASIC" (no difference in this core)
    parameter CHANNELS = 4,        // 1 .. 8
    parameter CW       = 16        // counter width, 2 .. 32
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
    output reg  [CHANNELS-1:0] pwm_out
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
        mapped = (i < 6'd4 + CHANNELS) || (i >= 6'd12 && i < 6'd12 + CHANNELS);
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

    reg                en, center, down, run;
    reg  [15:0]        psc, pcnt;
    reg  [CW-1:0]      period, period_a, cnt;
    reg  [CHANNELS-1:0] pol;
    reg  [CW-1:0]      duty   [0:CHANNELS-1];
    reg  [CW:0]        duty_a [0:CHANNELS-1];   // active (shadow) copy, with the dither step
    reg  [3:0]         frac   [0:CHANNELS-1];
    reg  [3:0]         acc    [0:CHANNELS-1];

    wire tick = (pcnt >= psc);
    wire top  = (cnt >= period_a - 1'b1);
    // true on the last counter step of a period
    wire last = center ? (down && cnt == 0) : top;

    reg [31:0] rmux;
    integer k;
    always @* begin
        rmux = 32'd0;
        case (ridx)
            6'd0: rmux[1:0] = {center, en};
            6'd1: rmux[15:0] = psc;
            6'd2: rmux[CW-1:0] = period;
            6'd3: rmux[CHANNELS-1:0] = pol;
            default:
                for (k = 0; k < CHANNELS; k = k + 1) begin
                    if (ridx == 4 + k)  rmux[CW-1:0] = duty[k];
                    if (ridx == 12 + k) rmux[3:0]    = frac[k];
                end
        endcase
    end

    integer c;
    always @(posedge aclk) begin
        if (!aresetn) begin
            en <= 1'b0; center <= 1'b0; psc <= 0; period <= 0; pol <= 0;
            for (c = 0; c < CHANNELS; c = c + 1) begin duty[c] <= 0; frac[c] <= 0; end
        end else if (wr) begin
            if (widx == 6'd0 && wstrb[0]) {center, en} <= wdata[1:0];
            if (widx == 6'd1) psc    <= (psc    & ~wmask[15:0])   | (wdata[15:0]   & wmask[15:0]);
            if (widx == 6'd2) period <= (period & ~wmask[CW-1:0]) | (wdata[CW-1:0] & wmask[CW-1:0]);
            if (widx == 6'd3) pol    <= (pol    & ~wmask[CHANNELS-1:0]) | (wdata[CHANNELS-1:0] & wmask[CHANNELS-1:0]);
            for (c = 0; c < CHANNELS; c = c + 1)
                if (widx == 4 + c) duty[c] <= (duty[c] & ~wmask[CW-1:0]) | (wdata[CW-1:0] & wmask[CW-1:0]);
            for (c = 0; c < CHANNELS; c = c + 1)
                if (widx == 12 + c && wstrb[0]) frac[c] <= wdata[3:0];
        end
    end

    always @(posedge aclk) begin
        if (!aresetn || !en || !run) begin
            // idle: keep loading the shadows so the first period uses current values
            run      <= aresetn && en;
            pcnt <= 0; cnt <= 0; down <= 1'b0;
            period_a <= period;
            for (c = 0; c < CHANNELS; c = c + 1) begin duty_a[c] <= duty[c]; acc[c] <= 4'd0; end
        end else if (tick) begin
            pcnt <= 0;
            if (last) begin
                cnt <= 0; down <= 1'b0;
                period_a <= period;
                for (c = 0; c < CHANNELS; c = c + 1) begin
                    // first-order accumulator: its carry adds one step to this period
                    duty_a[c] <= {1'b0, duty[c]} + (({1'b0, acc[c]} + {1'b0, frac[c]}) >> 4);
                    acc[c]    <= acc[c] + frac[c];
                end
            end else if (!center)  cnt <= cnt + 1'b1;
            else if (down)         cnt <= cnt - 1'b1;
            else if (top)          down <= 1'b1;        // the top value is held twice
            else                   cnt <= cnt + 1'b1;
            if (period_a == 0) begin cnt <= 0; down <= 1'b0; period_a <= period; end
        end else
            pcnt <= pcnt + 1'b1;
    end

    always @(posedge aclk) begin
        for (c = 0; c < CHANNELS; c = c + 1)
            if (!aresetn)                                pwm_out[c] <= 1'b0;
            else if (run && en && period_a != 0)         pwm_out[c] <= (cnt < duty_a[c]) ^ pol[c];
            else                                         pwm_out[c] <= pol[c];
    end
endmodule
