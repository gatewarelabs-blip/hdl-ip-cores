// -----------------------------------------------------------------------------
// sync_fifo : single-clock FIFO, depth = 2**AW, block/distributed-RAM friendly.
//
//  * Memory has no reset and a registered read port -> infers BRAM/LUTRAM.
//  * Pointers carry one extra wrap bit, so the full depth is usable (no
//    "one slot wasted") and `level` is a simple subtraction.
//  * Read latency is 1 cycle: `dout_valid` pulses with the data that was
//    requested by `rd_en` in the previous cycle.
//  * Writes while full and reads while empty are ignored (no corruption).
//  * Run-time configuration: cfg_limit sets the usable depth (tie to 2**AW for the
//    full memory), cfg_pf / cfg_pe set the programmable full / empty thresholds.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module sync_fifo #(
    parameter TARGET = "FPGA",
    parameter DW = 8,
    parameter AW = 4                 // depth = 2**AW
) (
    input  wire          clk,
    input  wire          rst,        // synchronous, active high

    input  wire          wr_en,
    input  wire [DW-1:0] din,
    output wire          full,

    input  wire          rd_en,
    output reg  [DW-1:0] dout,
    output reg           dout_valid,
    output wire          empty,

    output wire [AW:0]   level,      // number of stored words

    // ---- run-time configuration ----
    input  wire [AW:0]   cfg_limit,  // usable depth (<= 2**AW): full when level >= cfg_limit
    input  wire [AW:0]   cfg_pf,     // prog_full  when level >= cfg_pf
    input  wire [AW:0]   cfg_pe,     // prog_empty when level <= cfg_pe
    output wire          prog_full,
    output wire          prog_empty
);
    reg [DW-1:0] mem [0:(1<<AW)-1];
    reg [AW:0]   wptr, rptr;

    assign level = wptr - rptr;
    assign empty = (wptr == rptr);
    assign full  = (level >= cfg_limit);
    assign prog_full  = (level >= cfg_pf);
    assign prog_empty = (level <= cfg_pe);

    wire do_wr = wr_en & ~full;
    wire do_rd = rd_en & ~empty;

    // RAM (no reset -> maps to block RAM)
    always @(posedge clk) begin
        if (do_wr) mem[wptr[AW-1:0]] <= din;
        if (do_rd) dout <= mem[rptr[AW-1:0]];
    end

    always @(posedge clk) begin
        if (rst) begin
            wptr       <= {(AW+1){1'b0}};
            rptr       <= {(AW+1){1'b0}};
            dout_valid <= 1'b0;
        end else begin
            if (do_wr) wptr <= wptr + 1'b1;
            if (do_rd) rptr <= rptr + 1'b1;
            dout_valid <= do_rd;
        end
    end
endmodule
