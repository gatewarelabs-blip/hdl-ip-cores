// -----------------------------------------------------------------------------
// axis_fifo : AXI4-Stream FIFO (tdata + tlast + tuser), full throughput.
//
//  * Storage is the BRAM-friendly sync_fifo (registered read).
//  * A 2-entry output stage (register + skid) absorbs the read latency, so the
//    master port runs at 1 word/clock with a registered tdata/tvalid and
//    arbitrary back-pressure, with no combinational path from m_tready to the
//    storage RAM data path (only to the read-enable).
//  * Depth = 2**AW (+2 words in the output stage).
//  * `level` = words currently in the RAM (not counting the output stage).
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module axis_fifo #(
    parameter TARGET = "FPGA",
    parameter DW = 32,
    parameter UW = 1,                   // tuser width (>= 1; tie off if unused)
    parameter AW = 9                    // depth 2**AW
) (
    input  wire          clk,
    input  wire          rst,

    input  wire [DW-1:0] s_tdata,
    input  wire          s_tlast,
    input  wire [UW-1:0] s_tuser,
    input  wire          s_tvalid,
    output wire          s_tready,

    output wire [DW-1:0] m_tdata,
    output wire          m_tlast,
    output wire [UW-1:0] m_tuser,
    output wire          m_tvalid,
    input  wire          m_tready,

    output wire [AW:0]   level,

    // ---- run-time configuration ----
    input  wire [AW:0]   cfg_limit,   // usable RAM depth (<= 2**AW)
    input  wire [AW:0]   cfg_pf,      // prog_full threshold
    output wire          prog_full
);
    localparam PW = DW + UW + 1;

    wire          full, empty, arr;
    wire [PW-1:0] dout;
    wire          rd_en;

    sync_fifo #(.TARGET(TARGET), .DW(PW), .AW(AW)) u_ram (
        .clk(clk), .rst(rst),
        .wr_en(s_tvalid), .din({s_tuser, s_tlast, s_tdata}), .full(full),
        .rd_en(rd_en), .dout(dout), .dout_valid(arr), .empty(empty),
        .level(level), .cfg_limit(cfg_limit), .cfg_pf(cfg_pf), .cfg_pe({(AW+1){1'b0}}),
        .prog_full(prog_full), .prog_empty());

    assign s_tready = ~full;

    // output stage: out (head) + skid (second)
    reg [PW-1:0] out_d, skid_d;
    reg          out_v, skid_v;

    wire pop = out_v & m_tready;
    // items after this cycle (before a new read lands next cycle) must be <= 1
    wire [1:0] occ = out_v + skid_v + arr - pop;
    assign rd_en = ~empty & (occ < 2);

    reg          o_v, s_v;
    reg [PW-1:0] o_d, s_d;
    always @* begin
        o_v = out_v; s_v = skid_v; o_d = out_d; s_d = skid_d;
        if (pop) begin o_v = s_v; o_d = s_d; s_v = 1'b0; end
        if (arr) begin
            if (!o_v) begin o_v = 1'b1; o_d = dout; end
            else      begin s_v = 1'b1; s_d = dout; end
        end
    end

    always @(posedge clk) begin
        if (rst) begin
            out_v <= 1'b0; skid_v <= 1'b0;
        end else begin
            out_v <= o_v; skid_v <= s_v;
        end
        out_d  <= o_d;
        skid_d <= s_d;
    end

    assign m_tvalid = out_v;
    assign {m_tuser, m_tlast, m_tdata} = out_d;
endmodule
