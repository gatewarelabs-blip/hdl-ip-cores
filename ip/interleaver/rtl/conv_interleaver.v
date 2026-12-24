// -----------------------------------------------------------------------------
// conv_interleaver (BASIC) : convolutional (Forney / Ramsey type I) interleaver
//                            and deinterleaver with compile-time B and M,
//                            one symbol per clock.
//
//  B branches, branch i delays its symbols by i*M (interleaver) or (B-1-i)*M
//  (deinterleaver) symbol periods *of that branch*. Symbols are distributed
//  round-robin over the branches. Interleaver followed by a deinterleaver with the
//  same (B, M) gives a constant delay of (B-1)*M*B symbols.
//  (DVB-T/ATSC/DVB-C style: B = 12, M = 17 for RS(204,188), etc.)
//
//  `in_first` marks the first symbol of a frame/sync period: with in_valid it
//  forces the branch counter to 0 (frame synchronisation, e.g. the MPEG sync byte).
//  One single-port RAM (read-first) holds all branch FIFOs back to back (needs
//  M*B*(B-1)/2 words); one pointer per branch. Output registered (latency 2).
//  The first symbols out of the interleaver come from the RAM's initial fill (0).
//
//  The ADVANCED version takes B, M and the direction as run-time inputs.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module conv_interleaver #(
    parameter TARGET = "FPGA",
    parameter DW    = 8,
    parameter B     = 12,
    parameter M     = 17,
    parameter DEINT = 0
) (
    input  wire                     clk,
    input  wire                     rst,

    input  wire                     in_valid,
    input  wire                     in_first,
    input  wire [DW-1:0]            in_data,

    output reg                      out_valid,
    output reg  [DW-1:0]            out_data
);
    localparam DEPTH = (M * B * (B - 1)) / 2;
    localparam AW    = (DEPTH > 2) ? $clog2(DEPTH + 1) : 2;
    localparam BW    = $clog2(B + 1);
    localparam [AW-1:0] LEN0 = DEINT ? ((B - 1) * M) : 0;

    reg [DW-1:0]  mem [0:(1<<AW)-1];
    reg [AW-1:0]  ptr [0:B-1];
    integer       mi;
    // FPGA: the RAM starts as zeros, so the "empty" start-up fill is deterministic.
    // ASIC: no power-up value exists; the first (B-1)*M*B output symbols (the fill) are undefined.
    generate if (TARGET == "FPGA") begin : g_init
        initial for (mi = 0; mi < (1<<AW); mi = mi + 1) mem[mi] = 0;
    end endgenerate

    reg [BW-1:0]  br;                          // current branch
    reg [AW-1:0]  base;                        // start address of branch br
    reg [AW-1:0]  len;                         // FIFO length of branch br

    wire [BW-1:0] br_u   = in_first ? {BW{1'b0}} : br;
    wire [AW-1:0] base_u = in_first ? {AW{1'b0}} : base;
    wire [AW-1:0] len_u  = in_first ? LEN0 : len;

    wire [AW-1:0] p      = ptr[br_u];
    wire [AW-1:0] addr   = base_u + p;
    wire          bypass = (len_u == 0);

    integer k;
    reg [DW-1:0] rd;
    reg          byp_d;
    reg [DW-1:0] din_d;
    reg          v_d;

    always @(posedge clk) begin
        v_d <= 1'b0;
        if (rst) begin
            br <= 0; base <= 0; len <= LEN0;
            for (k = 0; k < B; k = k + 1) ptr[k] <= 0;
            out_valid <= 1'b0;
        end else if (in_valid) begin
            rd <= mem[addr];                                   // RAM: read-first
            if (!bypass) mem[addr] <= in_data;
            byp_d <= bypass; din_d <= in_data; v_d <= 1'b1;
            if (!bypass) ptr[br_u] <= (p == len_u - 1'b1) ? {AW{1'b0}} : p + 1'b1;
            if (br_u == B - 1) begin
                br <= 0; base <= 0; len <= LEN0;
            end else begin
                br   <= br_u + 1'b1;
                base <= base_u + len_u;
                len  <= DEINT ? len_u - M : len_u + M;
            end
        end
        out_valid <= v_d;
        out_data  <= byp_d ? din_d : rd;
    end
endmodule
