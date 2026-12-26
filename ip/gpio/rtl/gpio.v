// -----------------------------------------------------------------------------
// gpio : general purpose I/O with AXI4-Lite registers and edge interrupts.
//   0x00 OUT      0x04 DIR (1 = output)   0x08 IN (read only, synchronised)
//   0x0C RISE_EN  0x10 FALL_EN            0x14 IRQ_STATUS (write 1 to clear)
//   0x18 SET      0x1C CLR                0x20 TOGGLE   (write only, atomic)
//   Edge recorder (LOG_DEPTH entries, 0 removes it). Every clock with an enabled
//   edge stores the pin values and the time, so bounce or a protocol can be read
//   back afterwards:
//   0x24 LOG_STATUS  [7:0] entries, bit8 overflow (write 1 clears), write bit31 = flush
//   0x28 LOG_TIME    clock count of the oldest entry (does not remove it)
//   0x2C LOG_PINS    pins of the oldest entry; reading removes the entry
// Connect each pin as:  assign pin = gpio_oe[i] ? gpio_out[i] : 1'bz;
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module gpio #(
    parameter TARGET = "FPGA",     // "FPGA" or "ASIC"
    parameter WIDTH  = 16,         // 1 .. 32 pins
    parameter LOG_DEPTH = 16       // edge recorder entries: 0 or a power of two, 2 .. 128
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
    input  wire [WIDTH-1:0] gpio_in,
    output wire [WIDTH-1:0] gpio_out,
    output wire [WIDTH-1:0] gpio_oe,
    output reg              irq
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
        mapped = (i <= 6'd11);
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

    reg  [WIDTH-1:0] out_q, dir_q, rise_q, fall_q, stat_q, prev_q;
    wire [WIDTH-1:0] in_s;
    cdc_sync #(.TARGET(TARGET), .W(WIDTH), .STAGES(2)) u_sync (.clk(aclk), .d(gpio_in), .q(in_s));
    assign gpio_out = out_q;
    assign gpio_oe  = dir_q;

    wire [WIDTH-1:0] wd = wdata[WIDTH-1:0], wm = wmask[WIDTH-1:0];
    wire [WIDTH-1:0] ev = (in_s & ~prev_q & rise_q) | (~in_s & prev_q & fall_q);
    wire [WIDTH-1:0] w1c = (wr && widx == 6'd5) ? (wd & wm) : {WIDTH{1'b0}};

    // ---- edge recorder ----
    wire [7:0]  log_level;
    wire        log_over;
    wire [31:0] log_time;
    wire [WIDTH-1:0] log_pins;
    generate
        if (LOG_DEPTH > 0) begin : g_log
            localparam PW = $clog2(LOG_DEPTH);
            reg [32+WIDTH-1:0] ram [0:LOG_DEPTH-1];
            reg [PW:0]  wp, rp;
            reg [31:0]  now;
            reg         over;
            wire [PW:0] level = wp - rp;
            wire        full  = level[PW];
            wire        push  = |ev;
            wire        pop   = rd && ridx == 6'd11 && level != 0;
            wire        flush = wr && widx == 6'd9 && wstrb[3] && wdata[31];
            always @(posedge aclk) begin
                if (push && !full) ram[wp[PW-1:0]] <= {now, in_s};
                if (!aresetn) begin
                    wp <= 0; rp <= 0; now <= 0; over <= 1'b0;
                end else begin
                    now <= now + 1'b1;
                    if (push && !full) wp <= wp + 1'b1;
                    if (flush)    rp <= wp;
                    else if (pop) rp <= rp + 1'b1;
                    if (push && full)                            over <= 1'b1;
                    else if (wr && widx == 6'd9 && wstrb[1] && wdata[8]) over <= 1'b0;
                end
            end
            assign log_level = level;
            assign log_over  = over;
            assign log_time  = level != 0 ? ram[rp[PW-1:0]][WIDTH +: 32] : 32'd0;
            assign log_pins  = level != 0 ? ram[rp[PW-1:0]][WIDTH-1:0] : {WIDTH{1'b0}};
        end else begin : g_nolog
            assign log_level = 8'd0;
            assign log_over  = 1'b0;
            assign log_time  = 32'd0;
            assign log_pins  = {WIDTH{1'b0}};
        end
    endgenerate

    reg [31:0] rmux;
    always @* begin
        rmux = 32'd0;
        case (ridx)
            6'd0: rmux[WIDTH-1:0] = out_q;
            6'd1: rmux[WIDTH-1:0] = dir_q;
            6'd2: rmux[WIDTH-1:0] = in_s;
            6'd3: rmux[WIDTH-1:0] = rise_q;
            6'd4: rmux[WIDTH-1:0] = fall_q;
            6'd5: rmux[WIDTH-1:0] = stat_q;
            6'd9: rmux[8:0] = {log_over, log_level};
            6'd10: rmux = log_time;
            6'd11: rmux[WIDTH-1:0] = log_pins;
            default: ;
        endcase
    end

    always @(posedge aclk) begin
        prev_q <= in_s;
        if (!aresetn) begin
            out_q <= 0; dir_q <= 0; rise_q <= 0; fall_q <= 0; stat_q <= 0; irq <= 1'b0;
        end else begin
            stat_q <= (stat_q & ~w1c) | ev;      // a new edge wins over a clear
            irq    <= |stat_q;
            if (wr) case (widx)
                6'd0: out_q  <= (out_q  & ~wm) | (wd & wm);
                6'd1: dir_q  <= (dir_q  & ~wm) | (wd & wm);
                6'd3: rise_q <= (rise_q & ~wm) | (wd & wm);
                6'd4: fall_q <= (fall_q & ~wm) | (wd & wm);
                6'd6: out_q  <= out_q |  (wd & wm);
                6'd7: out_q  <= out_q & ~(wd & wm);
                6'd8: out_q  <= out_q ^  (wd & wm);
                default: ;
            endcase
        end
    end
endmodule
