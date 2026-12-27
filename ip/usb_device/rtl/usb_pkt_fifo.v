// -----------------------------------------------------------------------------
// usb_pkt_fifo : single-clock first-word-fall-through FIFO with packet commit /
// rollback on both sides. Depth = 2**AW, block/distributed-RAM friendly.
//
//  Write side: words become visible to the reader only after wr_commit (which
//  includes a word written in the same cycle); wr_rollback discards them.
//  Read side : words are freed only after rd_commit; rd_rollback replays them
//  (a USB packet that was not acknowledged is sent again).
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module usb_pkt_fifo #(
    parameter TARGET = "FPGA",
    parameter DW = 8,
    parameter AW = 7
) (
    input  wire          clk,
    input  wire          rst,            // also used to flush

    input  wire          wr_en,          // ignored when full
    input  wire [DW-1:0] din,
    input  wire          wr_commit,
    input  wire          wr_rollback,
    output wire [AW:0]   space,          // free words

    input  wire          rd_en,          // consume dout (only while rd_valid)
    output reg  [DW-1:0] dout,
    output reg           rd_valid,
    input  wire          rd_commit,
    input  wire          rd_rollback,
    output wire [AW:0]   level           // committed words not yet freed
);
    localparam [AW:0] DEPTH = {1'b1, {AW{1'b0}}};
    reg [DW-1:0] mem [0:(1<<AW)-1];
    reg [AW:0]   wp, wpc, rp, rpc;

    assign space = DEPTH - (wp - rpc);
    assign level = wpc - rpc;

    wire do_wr = wr_en && (space != 0) && !wr_rollback;
    wire do_rd = rd_en && rd_valid;
    wire [AW:0] wp_next = wr_rollback ? wpc : (do_wr ? wp + 1'b1 : wp);
    wire [AW:0] rp_next = rd_rollback ? rpc : (do_rd ? rp + 1'b1 : rp);

    always @(posedge clk) begin
        if (do_wr) mem[wp[AW-1:0]] <= din;
        dout <= mem[rp_next[AW-1:0]];
    end

    always @(posedge clk) begin
        if (rst) begin
            wp <= 0; wpc <= 0; rp <= 0; rpc <= 0; rd_valid <= 1'b0;
        end else begin
            wp <= wp_next;
            if (wr_commit) wpc <= wp_next;
            rp <= rp_next;
            if (rd_commit) rpc <= rp_next;
            rd_valid <= (rp_next != wpc);
        end
    end
endmodule
