// -----------------------------------------------------------------------------
// axil_crossbar (BASIC) : NM-master x NS-slave AXI4-Lite crossbar / interconnect.
//
//  * Address decode: slave s is selected when (addr & SLAVE_MASK[s]) == SLAVE_BASE[s]
//    (lowest matching s wins). An address that matches no slave is answered by an
//    internal DECERR (2'b11) responder - no master ever hangs.
//  * Per-slave round-robin arbitration, separate for the write and read paths.
//    Reads and writes of different masters to different slaves proceed in parallel.
//  * A master has at most ONE outstanding write and ONE outstanding read, so
//    responses are always returned in order (AXI4-Lite has no IDs).
//  * A write is forwarded once the master presents AW and W together; both are then
//    passed independently to the slave. Data and address are never buffered: the
//    crossbar adds no latency registers, only the arbitration/lock state.
//  * Parameters: SLAVE_BASE / SLAVE_MASK are packed, slave s at [s*AW +: AW].
//
//  Port naming (from the crossbar's point of view): s_* faces the masters
//  (the crossbar is their slave), m_* faces the slaves. All buses are flattened:
//  master i at [i*W +: W], slave s at [s*W +: W].
//
//  A planned ADVANCED edition would add registered pipeline stages for timing closure, multiple
//  outstanding transactions per master, run-time programmable address map and
//  per-master access permissions.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module axil_crossbar #(
    parameter TARGET = "FPGA",
    parameter NM = 2,
    parameter NS = 2,
    parameter AW = 32,
    parameter DW = 32,
    parameter [NS*AW-1:0] SLAVE_BASE = {32'h1000_0000, 32'h0000_0000},
    parameter [NS*AW-1:0] SLAVE_MASK = {32'hF000_0000, 32'hF000_0000}
) (
    input  wire                 aclk,
    input  wire                 aresetn,

    // ---- masters side ----
    input  wire [NM*AW-1:0]     s_awaddr,
    input  wire [NM*3-1:0]      s_awprot,
    input  wire [NM-1:0]        s_awvalid,
    output wire [NM-1:0]        s_awready,
    input  wire [NM*DW-1:0]     s_wdata,
    input  wire [NM*DW/8-1:0]   s_wstrb,
    input  wire [NM-1:0]        s_wvalid,
    output wire [NM-1:0]        s_wready,
    output wire [NM*2-1:0]      s_bresp,
    output wire [NM-1:0]        s_bvalid,
    input  wire [NM-1:0]        s_bready,
    input  wire [NM*AW-1:0]     s_araddr,
    input  wire [NM*3-1:0]      s_arprot,
    input  wire [NM-1:0]        s_arvalid,
    output wire [NM-1:0]        s_arready,
    output wire [NM*DW-1:0]     s_rdata,
    output wire [NM*2-1:0]      s_rresp,
    output wire [NM-1:0]        s_rvalid,
    input  wire [NM-1:0]        s_rready,

    // ---- slaves side ----
    output wire [NS*AW-1:0]     m_awaddr,
    output wire [NS*3-1:0]      m_awprot,
    output wire [NS-1:0]        m_awvalid,
    input  wire [NS-1:0]        m_awready,
    output wire [NS*DW-1:0]     m_wdata,
    output wire [NS*DW/8-1:0]   m_wstrb,
    output wire [NS-1:0]        m_wvalid,
    input  wire [NS-1:0]        m_wready,
    input  wire [NS*2-1:0]      m_bresp,
    input  wire [NS-1:0]        m_bvalid,
    output wire [NS-1:0]        m_bready,
    output wire [NS*AW-1:0]     m_araddr,
    output wire [NS*3-1:0]      m_arprot,
    output wire [NS-1:0]        m_arvalid,
    input  wire [NS-1:0]        m_arready,
    input  wire [NS*DW-1:0]     m_rdata,
    input  wire [NS*2-1:0]      m_rresp,
    input  wire [NS-1:0]        m_rvalid,
    output wire [NS-1:0]        m_rready
);
    localparam TW = $clog2(NS + 1);
    localparam OW = (NM > 1) ? $clog2(NM) : 1;
    localparam NT = NS + 1;                       // targets: NS slaves + DECERR responder

    // ---------------- address decode (per master) ----------------
    function [TW-1:0] decode;
        input [AW-1:0] a;
        integer s;
        reg found;
        begin
            decode = NS; found = 1'b0;
            for (s = 0; s < NS; s = s + 1)
                if (!found && ((a & SLAVE_MASK[s*AW +: AW]) == SLAVE_BASE[s*AW +: AW])) begin
                    decode = s; found = 1'b1;
                end
        end
    endfunction

    wire [NM*TW-1:0] w_tgt, r_tgt;
    genvar gi, gt;
    generate
        for (gi = 0; gi < NM; gi = gi + 1) begin : g_dec
            assign w_tgt[gi*TW +: TW] = decode(s_awaddr[gi*AW +: AW]);
            assign r_tgt[gi*TW +: TW] = decode(s_araddr[gi*AW +: AW]);
        end
    endgenerate

    // per-target vectors back towards the masters
    wire [NT*NM-1:0] wlock_v, rlock_v;           // master i is currently owned by target t
    wire [NT*NM-1:0] awrdy_v, wrdy_v, bval_v, arrdy_v, rval_v;
    wire [NT*NM*2-1:0] bresp_v, rresp_v;
    wire [NT*NM*DW-1:0] rdata_v;

    // lock masks (OR over targets)
    reg [NM-1:0] w_lock_m, r_lock_m;
    integer lt;
    always @* begin
        w_lock_m = 0; r_lock_m = 0;
        for (lt = 0; lt < NT; lt = lt + 1) begin
            w_lock_m = w_lock_m | wlock_v[lt*NM +: NM];
            r_lock_m = r_lock_m | rlock_v[lt*NM +: NM];
        end
    end

    // ---------------- one write FSM and one read FSM per target ----------------
    generate
        for (gt = 0; gt < NT; gt = gt + 1) begin : g_tgt
            // ======================= write path =======================
            reg              wbusy, aw_done, w_done;
            reg  [OW-1:0]    wowner, wrr;
            wire [NM-1:0]    wreq;
            for (gi = 0; gi < NM; gi = gi + 1) begin : g_wreq
                assign wreq[gi] = s_awvalid[gi] & s_wvalid[gi] & ~w_lock_m[gi] &
                                  (w_tgt[gi*TW +: TW] == gt);
            end
            reg              wg_v;
            reg  [OW-1:0]    wg_i;
            integer          wk, widx;
            always @* begin
                wg_v = 1'b0; wg_i = 0;
                for (wk = 1; wk <= NM; wk = wk + 1) begin
                    widx = wrr + wk; if (widx >= NM) widx = widx - NM;
                    if (!wg_v && wreq[widx]) begin wg_v = 1'b1; wg_i = widx; end
                end
            end

            wire t_awvalid = wbusy & ~aw_done & s_awvalid[wowner];
            wire t_wvalid  = wbusy & ~w_done  & s_wvalid[wowner];
            wire t_awready, t_wready, t_bvalid, t_bready;
            wire [1:0] t_bresp;
            assign t_bready = wbusy & s_bready[wowner];

            if (gt < NS) begin : g_real
                assign m_awaddr[gt*AW +: AW]     = s_awaddr[wowner*AW +: AW];
                assign m_awprot[gt*3 +: 3]       = s_awprot[wowner*3 +: 3];
                assign m_awvalid[gt]             = t_awvalid;
                assign m_wdata[gt*DW +: DW]      = s_wdata[wowner*DW +: DW];
                assign m_wstrb[gt*DW/8 +: DW/8]  = s_wstrb[wowner*DW/8 +: DW/8];
                assign m_wvalid[gt]              = t_wvalid;
                assign m_bready[gt]              = t_bready;
                assign t_awready = m_awready[gt];
                assign t_wready  = m_wready[gt];
                assign t_bvalid  = m_bvalid[gt];
                assign t_bresp   = m_bresp[gt*2 +: 2];
            end else begin : g_err
                assign t_awready = 1'b1;
                assign t_wready  = 1'b1;
                assign t_bvalid  = wbusy & aw_done & w_done;
                assign t_bresp   = 2'b11;
            end

            wire aw_hs = t_awvalid & t_awready;
            wire w_hs  = t_wvalid  & t_wready;
            wire b_hs  = t_bvalid  & t_bready;

            always @(posedge aclk) begin
                if (!aresetn) begin
                    wbusy <= 1'b0; aw_done <= 1'b0; w_done <= 1'b0; wowner <= 0; wrr <= 0;
                end else if (!wbusy) begin
                    if (wg_v) begin wbusy <= 1'b1; wowner <= wg_i; wrr <= wg_i; aw_done <= 1'b0; w_done <= 1'b0; end
                end else begin
                    if (aw_hs) aw_done <= 1'b1;
                    if (w_hs)  w_done  <= 1'b1;
                    if (b_hs)  wbusy   <= 1'b0;
                end
            end

            for (gi = 0; gi < NM; gi = gi + 1) begin : g_wback
                wire mine = wbusy & (wowner == gi);
                assign wlock_v[gt*NM + gi]                = mine;
                assign awrdy_v[gt*NM + gi]                = mine & ~aw_done & t_awready;
                assign wrdy_v [gt*NM + gi]                = mine & ~w_done  & t_wready;
                assign bval_v [gt*NM + gi]                = mine & t_bvalid;
                assign bresp_v[(gt*NM + gi)*2 +: 2]       = mine ? t_bresp : 2'b00;
            end

            // ======================= read path =======================
            reg              rbusy, ar_done;
            reg  [OW-1:0]    rowner, rrr;
            wire [NM-1:0]    rreq;
            for (gi = 0; gi < NM; gi = gi + 1) begin : g_rreq
                assign rreq[gi] = s_arvalid[gi] & ~r_lock_m[gi] & (r_tgt[gi*TW +: TW] == gt);
            end
            reg              rg_v;
            reg  [OW-1:0]    rg_i;
            integer          rk, ridx;
            always @* begin
                rg_v = 1'b0; rg_i = 0;
                for (rk = 1; rk <= NM; rk = rk + 1) begin
                    ridx = rrr + rk; if (ridx >= NM) ridx = ridx - NM;
                    if (!rg_v && rreq[ridx]) begin rg_v = 1'b1; rg_i = ridx; end
                end
            end

            wire t_arvalid = rbusy & ~ar_done & s_arvalid[rowner];
            wire t_arready, t_rvalid, t_rready;
            wire [DW-1:0] t_rdata;
            wire [1:0]    t_rresp;
            assign t_rready = rbusy & s_rready[rowner];

            if (gt < NS) begin : g_rreal
                assign m_araddr[gt*AW +: AW] = s_araddr[rowner*AW +: AW];
                assign m_arprot[gt*3 +: 3]   = s_arprot[rowner*3 +: 3];
                assign m_arvalid[gt]         = t_arvalid;
                assign m_rready[gt]          = t_rready;
                assign t_arready = m_arready[gt];
                assign t_rvalid  = m_rvalid[gt];
                assign t_rdata   = m_rdata[gt*DW +: DW];
                assign t_rresp   = m_rresp[gt*2 +: 2];
            end else begin : g_rerr
                assign t_arready = 1'b1;
                assign t_rvalid  = rbusy & ar_done;
                assign t_rdata   = {DW{1'b0}};
                assign t_rresp   = 2'b11;
            end

            wire ar_hs = t_arvalid & t_arready;
            wire r_hs  = t_rvalid  & t_rready;

            always @(posedge aclk) begin
                if (!aresetn) begin
                    rbusy <= 1'b0; ar_done <= 1'b0; rowner <= 0; rrr <= 0;
                end else if (!rbusy) begin
                    if (rg_v) begin rbusy <= 1'b1; rowner <= rg_i; rrr <= rg_i; ar_done <= 1'b0; end
                end else begin
                    if (ar_hs) ar_done <= 1'b1;
                    if (r_hs)  rbusy   <= 1'b0;
                end
            end

            for (gi = 0; gi < NM; gi = gi + 1) begin : g_rback
                wire mine = rbusy & (rowner == gi);
                assign rlock_v[gt*NM + gi]                    = mine;
                assign arrdy_v[gt*NM + gi]                    = mine & ~ar_done & t_arready;
                assign rval_v [gt*NM + gi]                    = mine & t_rvalid;
                assign rresp_v[(gt*NM + gi)*2 +: 2]           = mine ? t_rresp : 2'b00;
                assign rdata_v[(gt*NM + gi)*DW +: DW]         = mine ? t_rdata : {DW{1'b0}};
            end
        end
    endgenerate

    // ---------------- combine per-target responses for each master ----------------
    reg [NM-1:0]    o_awready, o_wready, o_bvalid, o_arready, o_rvalid;
    reg [NM*2-1:0]  o_bresp, o_rresp;
    reg [NM*DW-1:0] o_rdata;
    integer ct, ci;
    always @* begin
        o_awready = 0; o_wready = 0; o_bvalid = 0; o_arready = 0; o_rvalid = 0;
        o_bresp = 0; o_rresp = 0; o_rdata = 0;
        for (ct = 0; ct < NT; ct = ct + 1) begin
            o_awready = o_awready | awrdy_v[ct*NM +: NM];
            o_wready  = o_wready  | wrdy_v [ct*NM +: NM];
            o_bvalid  = o_bvalid  | bval_v [ct*NM +: NM];
            o_arready = o_arready | arrdy_v[ct*NM +: NM];
            o_rvalid  = o_rvalid  | rval_v [ct*NM +: NM];
            o_bresp   = o_bresp   | bresp_v[ct*NM*2 +: NM*2];
            o_rresp   = o_rresp   | rresp_v[ct*NM*2 +: NM*2];
            o_rdata   = o_rdata   | rdata_v[ct*NM*DW +: NM*DW];
        end
    end
    assign s_awready = o_awready;
    assign s_wready  = o_wready;
    assign s_bvalid  = o_bvalid;
    assign s_bresp   = o_bresp;
    assign s_arready = o_arready;
    assign s_rvalid  = o_rvalid;
    assign s_rresp   = o_rresp;
    assign s_rdata   = o_rdata;
endmodule
