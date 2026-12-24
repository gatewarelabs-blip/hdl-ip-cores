// -----------------------------------------------------------------------------
// async_fifo : dual-clock FIFO (clock-domain crossing), depth = 2**AW.
//
//  * Gray-coded pointers, 2-FF synchronisers (cdc_sync).
//  * Full is generated in the write domain, empty in the read domain, both
//    registered (glitch-free, timing-friendly).
//  * Registered read port, 1-cycle latency (`rvalid`), BRAM friendly.
//  * Resets are synchronous per domain. Assert BOTH wrst and rrst together for
//    at least 3 cycles of the slower clock after power-up, and do not write /
//    read until both are released.
//  * AW >= 2.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module async_fifo #(
    parameter TARGET = "FPGA",
    parameter DW = 8,
    parameter AW = 4
) (
    // write domain
    input  wire          wclk,
    input  wire          wrst,
    input  wire          wr_en,
    input  wire [DW-1:0] wdata,
    output reg           wfull,

    // read domain
    input  wire          rclk,
    input  wire          rrst,
    input  wire          rd_en,
    output reg  [DW-1:0] rdata,
    output reg           rvalid,
    output reg           rempty
);
    reg [DW-1:0] mem [0:(1<<AW)-1];

    reg  [AW:0] wbin, wgray;
    reg  [AW:0] rbin, rgray;
    wire [AW:0] rgray_w;   // read pointer seen in write domain
    wire [AW:0] wgray_r;   // write pointer seen in read domain

    cdc_sync #(.TARGET(TARGET), .W(AW+1)) u_r2w (.clk(wclk), .d(rgray), .q(rgray_w));
    cdc_sync #(.TARGET(TARGET), .W(AW+1)) u_w2r (.clk(rclk), .d(wgray), .q(wgray_r));

    // ---------------- write side ----------------
    wire          do_wr    = wr_en & ~wfull;
    wire [AW:0]   wbin_n   = wbin + do_wr;
    wire [AW:0]   wgray_n  = (wbin_n >> 1) ^ wbin_n;
    wire          wfull_n  = (wgray_n == {~rgray_w[AW:AW-1], rgray_w[AW-2:0]});

    always @(posedge wclk)
        if (do_wr) mem[wbin[AW-1:0]] <= wdata;

    always @(posedge wclk) begin
        if (wrst) begin
            wbin <= 0; wgray <= 0; wfull <= 1'b0;
        end else begin
            wbin <= wbin_n; wgray <= wgray_n; wfull <= wfull_n;
        end
    end

    // ---------------- read side -----------------
    wire          do_rd    = rd_en & ~rempty;
    wire [AW:0]   rbin_n   = rbin + do_rd;
    wire [AW:0]   rgray_n  = (rbin_n >> 1) ^ rbin_n;
    wire          rempty_n = (rgray_n == wgray_r);

    always @(posedge rclk)
        if (do_rd) rdata <= mem[rbin[AW-1:0]];

    always @(posedge rclk) begin
        if (rrst) begin
            rbin <= 0; rgray <= 0; rempty <= 1'b1; rvalid <= 1'b0;
        end else begin
            rbin <= rbin_n; rgray <= rgray_n; rempty <= rempty_n;
            rvalid <= do_rd;
        end
    end
endmodule
