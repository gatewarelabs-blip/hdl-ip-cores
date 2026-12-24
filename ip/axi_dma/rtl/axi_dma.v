// -----------------------------------------------------------------------------
// axi_dma (BASIC) : memory-to-memory DMA engine with an AXI4 master port.
//
//  * One descriptor at a time: start with src_addr, dst_addr and len_words
//    (number of DW-bit words). Addresses must be aligned to DW/8 bytes.
//  * The copy is split into INCR bursts of at most MAXBEATS beats that never cross a
//    4 KB boundary on the source or the destination side (AXI rule). Each chunk is
//    read completely into an internal buffer (store-and-forward) and then written.
//    Burst sizes are always the full bus width, strobes all ones.
//  * `busy` is high from `start` until the last write response; `done` pulses for
//    one clock when the transfer completes (also when len_words = 0). `err` is
//    set when any read or write response was not OKAY; the transfer is then aborted
//    after the offending burst. `err` clears at the next `start`.
//  * AXI IDs are not generated (tie awid/arid to 0 outside); one outstanding burst
//    per direction; no write data is sent for a chunk whose read failed.
//
//  A planned ADVANCED edition would overlap read and write bursts through a FIFO, supports
//  scatter-gather descriptor chains, fixed (non-incrementing) address modes,
//  unaligned transfers and a register interface with interrupt.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module axi_dma #(
    parameter TARGET = "FPGA",
    parameter AW       = 32,
    parameter DW       = 32,
    parameter LW       = 16,                 // width of the word counter
    parameter MAXBEATS = 16                  // 1..256
) (
    input  wire                 clk,
    input  wire                 rstn,

    // control
    input  wire                 start,       // pulse, ignored while busy
    input  wire [AW-1:0]        src_addr,
    input  wire [AW-1:0]        dst_addr,
    input  wire [LW-1:0]        len_words,
    output wire                 busy,
    output reg                  done,
    output reg                  err,

    // AXI4 master
    output reg  [AW-1:0]        araddr,
    output wire [7:0]           arlen,
    output wire [2:0]           arsize,
    output wire [1:0]           arburst,
    output reg                  arvalid,
    input  wire                 arready,
    input  wire [DW-1:0]        rdata,
    input  wire [1:0]           rresp,
    input  wire                 rlast,
    input  wire                 rvalid,
    output wire                 rready,

    output reg  [AW-1:0]        awaddr,
    output wire [7:0]           awlen,
    output wire [2:0]           awsize,
    output wire [1:0]           awburst,
    output reg                  awvalid,
    input  wire                 awready,
    output wire [DW-1:0]        wdata,
    output wire [DW/8-1:0]      wstrb,
    output wire                 wlast,
    output wire                 wvalid,
    input  wire                 wready,
    input  wire [1:0]           bresp,
    input  wire                 bvalid,
    output wire                 bready
);
    localparam BYTES = DW / 8;
    localparam BW    = $clog2(BYTES);
    localparam CW    = $clog2(MAXBEATS + 1);
    localparam PW    = (MAXBEATS > 1) ? $clog2(MAXBEATS) : 1;

    localparam S_IDLE = 3'd0, S_AR = 3'd1, S_RD = 3'd2, S_AW = 3'd3, S_WR = 3'd4, S_B = 3'd5, S_SETUP = 3'd6;
    reg [2:0]    st;
    reg [AW-1:0] src, dst;
    reg [LW-1:0] remain;
    reg [CW-1:0] n;                          // beats in the current chunk
    reg [CW-1:0] cnt;                        // beat counter (read and write)
    reg          rerr;
    reg [DW-1:0] buffer [0:MAXBEATS-1];

    assign busy    = (st != S_IDLE);
    assign arlen   = n - 1'b1;
    assign awlen   = n - 1'b1;
    assign arsize  = BW[2:0];
    assign awsize  = BW[2:0];
    assign arburst = 2'b01;
    assign awburst = 2'b01;
    assign wstrb   = {BYTES{1'b1}};

    // chunk size: min(remaining, MAXBEATS, beats to the next 4KB of src and dst)
    wire [AW-1:0] src_to4k = (13'd4096 - {1'b0, src[11:0]}) >> BW;       // 1..4096/BYTES
    wire [AW-1:0] dst_to4k = (13'd4096 - {1'b0, dst[11:0]}) >> BW;
    reg  [CW-1:0] next_n;
    always @* begin
        next_n = MAXBEATS;
        if (remain < next_n)  next_n = remain[CW-1:0];
        if (src_to4k < next_n) next_n = src_to4k[CW-1:0];
        if (dst_to4k < next_n) next_n = dst_to4k[CW-1:0];
    end

    assign rready = (st == S_RD);
    assign wvalid = (st == S_WR);
    assign wdata  = buffer[cnt[PW-1:0]];
    assign wlast  = (cnt == n - 1'b1);
    assign bready = (st == S_B);

    wire [AW-1:0] chunk_bytes = n << BW;

    always @(posedge clk) begin
        done <= 1'b0;
        if (!rstn) begin
            st <= S_IDLE; arvalid <= 1'b0; awvalid <= 1'b0; err <= 1'b0; rerr <= 1'b0;
            araddr <= 0; awaddr <= 0; n <= 0; cnt <= 0; remain <= 0; src <= 0; dst <= 0;
        end else begin
            case (st)
                S_IDLE: if (start) begin
                    src <= src_addr; dst <= dst_addr; remain <= len_words; err <= 1'b0;
                    if (len_words == 0) done <= 1'b1;
                    else st <= S_SETUP;
                end
                S_SETUP: begin                        // chunk setup (registers n from next_n)
                    n <= next_n; st <= S_AR; arvalid <= 1'b1; araddr <= src; rerr <= 1'b0; cnt <= 0;
                end
                S_AR: if (arvalid && arready) begin
                    arvalid <= 1'b0; st <= S_RD; cnt <= 0;
                end
                S_RD: if (rvalid) begin
                    buffer[cnt[PW-1:0]] <= rdata;
                    if (rresp != 2'b00) rerr <= 1'b1;
                    if (cnt == n - 1'b1) begin
                        cnt <= 0;
                        if (rerr || rresp != 2'b00) begin
                            err <= 1'b1; st <= S_IDLE; done <= 1'b1;     // abort: no write of failed data
                        end else begin
                            st <= S_AW; awvalid <= 1'b1; awaddr <= dst;
                        end
                    end else cnt <= cnt + 1'b1;
                end
                S_AW: if (awvalid && awready) begin
                    awvalid <= 1'b0; st <= S_WR; cnt <= 0;
                end
                S_WR: if (wready) begin
                    if (cnt == n - 1'b1) begin cnt <= 0; st <= S_B; end
                    else cnt <= cnt + 1'b1;
                end
                S_B: if (bvalid) begin
                    src <= src + chunk_bytes; dst <= dst + chunk_bytes; remain <= remain - n;
                    if (bresp != 2'b00) begin
                        err <= 1'b1; st <= S_IDLE; done <= 1'b1;
                    end else if (remain == n) begin
                        st <= S_IDLE; done <= 1'b1;
                    end else st <= S_SETUP;
                end
                default: st <= S_IDLE;
            endcase
        end
    end
endmodule
