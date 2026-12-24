// -----------------------------------------------------------------------------
// noc_router (BASIC) : 5-port wormhole router for a 2-D mesh Network-on-Chip,
//                      XY dimension-order routing, NVC virtual channels per port,
//                      credit-based flow control, round-robin allocation.
//
//  Ports 0..4 = LOCAL, NORTH (+y), EAST (+x), SOUTH (-y), WEST (-x). All buses are flattened,
//  port p at [p*W +: W].
//
//  Flit = {tail, head, payload[DATAW-1:0]}: HEAD = 01, BODY = 00, TAIL = 10, SINGLE-flit
//  packet = 11. The HEAD flit payload carries the destination: dest_x in
//  payload[CW-1:0], dest_y in payload[2*CW-1:CW]; the rest of its payload is free.
//  A packet's flits travel on ONE virtual channel (chosen by the sender, kept end to end)
//  and are never interleaved with another packet on the same VC of a link; different VCs
//  of a link interleave flit by flit.
//
//  Micro-architecture: input-buffered (one FIFO of DEPTH flits per port and VC), route
//  computed from the head flit (XY: correct x first, then y; deadlock-free on a mesh),
//  two-stage separable allocator (per input port: pick a VC; per output port: pick an
//  input; both round-robin) that moves one flit per output per cycle, registered outputs
//  (1 hop = 2 clocks when uncontended). An output VC is held by one packet from head to tail
//  (wormhole). Credits: the sender of a link counts free slots of the receiver's FIFO for each
//  VC (initially DEPTH); the receiver returns one credit pulse (in_credit) per flit it removes.
//
//  Links toward missing neighbours (mesh edges) are simply left unconnected / tied off; a
//  correct XY packet never uses them.
//
//  A planned ADVANCED edition would add adaptive and table-based routing, QoS (priority VCs, per-VC
//  weights), multicast, a single-cycle low-latency bypass, ECC-protected flits and
//  per-port performance counters.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module noc_vc_fifo #(
    parameter FW = 34,
    parameter DEPTH = 4
) (
    input  wire          clk,
    input  wire          rst,
    input  wire          push,
    input  wire [FW-1:0] din,
    input  wire          pop,
    output wire [FW-1:0] front,
    output wire          empty,
    output reg           overflow
);
    localparam PW = (DEPTH > 1) ? $clog2(DEPTH) : 1;
    reg [FW-1:0] mem [0:DEPTH-1];
    reg [PW-1:0] wp, rp;
    reg [PW:0]   cnt;
    assign empty = (cnt == 0);
    assign front = mem[rp];
    always @(posedge clk) begin
        if (rst) begin wp <= 0; rp <= 0; cnt <= 0; overflow <= 1'b0; end
        else begin
            if (push) begin
                mem[wp] <= din;
                wp <= (wp == DEPTH - 1) ? {PW{1'b0}} : wp + 1'b1;
                if (cnt == DEPTH && !pop) overflow <= 1'b1;
            end
            if (pop) rp <= (rp == DEPTH - 1) ? {PW{1'b0}} : rp + 1'b1;
            cnt <= cnt + (push ? 1 : 0) - (pop ? 1 : 0);
        end
    end
endmodule

module noc_router #(
    parameter X_ID   = 0,
    parameter Y_ID   = 0,
    parameter CW     = 4,               // coordinate width
    parameter DATAW  = 32,              // payload width (>= 2*CW)
    parameter NVC    = 2,
    parameter DEPTH  = 4,               // flits of buffering per port and VC (= initial credits)
    localparam VCW   = (NVC > 1) ? $clog2(NVC) : 1
) (
    input  wire                         clk,
    input  wire                         rst,

    // inputs (from neighbours / local source)
    input  wire [5*(DATAW+2)-1:0]       in_flit,
    input  wire [4:0]                   in_valid,
    input  wire [5*VCW-1:0]             in_vc,
    output reg  [5*NVC-1:0]             in_credit,      // credit return pulses (per input port and VC)

    // outputs (to neighbours / local sink)
    output reg  [5*(DATAW+2)-1:0]       out_flit,
    output reg  [4:0]                   out_valid,
    output reg  [5*VCW-1:0]             out_vc,
    input  wire [5*NVC-1:0]             out_credit,     // credits returned by the receivers
    output wire [4:0]                   overflow         // sticky: a FIFO overflowed (flow-control error)
);
    localparam FW  = DATAW + 2;
    localparam NIN = 5 * NVC;
    localparam CRW = $clog2(DEPTH + 1);
    localparam P_L = 3'd0, P_N = 3'd1, P_E = 3'd2, P_S = 3'd3, P_W = 3'd4;

    // ---------------- input FIFOs ----------------
    wire [NIN*FW-1:0] front_bus;
    wire [NIN-1:0]    empty_v, ovf_v;
    reg  [NIN-1:0]    pop_v;
    genvar gp, gv;
    generate
        for (gp = 0; gp < 5; gp = gp + 1) begin : g_p
            for (gv = 0; gv < NVC; gv = gv + 1) begin : g_v
                wire push = in_valid[gp] && (in_vc[gp*VCW +: VCW] == gv);
                noc_vc_fifo #(.FW(FW), .DEPTH(DEPTH)) f (.clk(clk), .rst(rst), .push(push), .din(in_flit[gp*FW +: FW]),
                    .pop(pop_v[gp*NVC+gv]), .front(front_bus[(gp*NVC+gv)*FW +: FW]), .empty(empty_v[gp*NVC+gv]),
                    .overflow(ovf_v[gp*NVC+gv]));
            end
            assign overflow[gp] = |ovf_v[gp*NVC +: NVC];
        end
    endgenerate

    // ---------------- state ----------------
    reg [NIN-1:0]       in_pkt;                // head sent, tail not yet
    reg [NIN*3-1:0]     cur_route;
    reg [NIN-1:0]       own_v;                 // output VC (o, v) is held by a packet; index o*NVC+v
    reg [NIN*CRW-1:0]   cred;                  // credits toward the receiver of output o, VC v
    reg [5*VCW-1:0]     rr1;
    reg [5*3-1:0]       rr2;

    // ---------------- allocation (combinational) ----------------
    reg [NIN*3-1:0]     tgt;
    reg [NIN-1:0]       elig;
    reg [4:0]           sel_ok;
    reg [5*VCW-1:0]     sel_v;
    reg [5*3-1:0]       sel_o;
    reg [4:0]           g_ok;
    reg [5*3-1:0]       g_i;
    integer i, v, o, k, idx, vv, ii;
    reg [FW-1:0]        fd;
    reg [CW-1:0]        dx, dy;
    reg [2:0]           rt, t;
    reg                 e;

    always @* begin
        elig = 0; tgt = 0; pop_v = 0;
        for (i = 0; i < 5; i = i + 1)
            for (v = 0; v < NVC; v = v + 1) begin
                idx = i*NVC + v;
                fd = front_bus[idx*FW +: FW];
                dx = fd[0 +: CW]; dy = fd[CW +: CW];
                if      (dx > X_ID) rt = P_E;
                else if (dx < X_ID) rt = P_W;
                else if (dy > Y_ID) rt = P_N;
                else if (dy < Y_ID) rt = P_S;
                else                rt = P_L;
                t = in_pkt[idx] ? cur_route[idx*3 +: 3] : rt;
                tgt[idx*3 +: 3] = t;
                e = ~empty_v[idx] & (in_pkt[idx] | fd[DATAW])                       // front is a head when not mid-packet
                    & (cred[(t*NVC + v)*CRW +: CRW] != 0)
                    & (in_pkt[idx] | ~own_v[t*NVC + v]);
                elig[idx] = e;
            end
        // stage 1: one VC per input port
        sel_ok = 0; sel_v = 0; sel_o = 0;
        for (i = 0; i < 5; i = i + 1)
            for (k = 1; k <= NVC; k = k + 1) begin
                vv = rr1[i*VCW +: VCW] + k; if (vv >= NVC) vv = vv - NVC;
                if (!sel_ok[i] && elig[i*NVC + vv]) begin
                    sel_ok[i] = 1'b1; sel_v[i*VCW +: VCW] = vv; sel_o[i*3 +: 3] = tgt[(i*NVC+vv)*3 +: 3];
                end
            end
        // stage 2: one input per output port
        g_ok = 0; g_i = 0;
        for (o = 0; o < 5; o = o + 1)
            for (k = 1; k <= 5; k = k + 1) begin
                ii = rr2[o*3 +: 3] + k; if (ii >= 5) ii = ii - 5;
                if (!g_ok[o] && sel_ok[ii] && sel_o[ii*3 +: 3] == o) begin g_ok[o] = 1'b1; g_i[o*3 +: 3] = ii; end
            end
        for (o = 0; o < 5; o = o + 1)
            if (g_ok[o]) pop_v[g_i[o*3 +: 3]*NVC + sel_v[g_i[o*3 +: 3]*VCW +: VCW]] = 1'b1;
    end

    // ---------------- state update ----------------
    reg [FW-1:0] gf;
    reg [VCW-1:0] gv_;
    integer gi_;
    always @(posedge clk) begin
        if (rst) begin
            in_pkt <= 0; cur_route <= 0; own_v <= 0; rr1 <= 0; rr2 <= 0;
            out_valid <= 0; out_flit <= 0; out_vc <= 0; in_credit <= 0;
            for (o = 0; o < 5; o = o + 1) for (v = 0; v < NVC; v = v + 1) cred[(o*NVC+v)*CRW +: CRW] <= DEPTH;
        end else begin
            out_valid <= 0;
            in_credit <= pop_v;                                        // one credit per removed flit
            // credits: + returned by the receivers, - one per flit sent
            for (o = 0; o < 5; o = o + 1)
                for (v = 0; v < NVC; v = v + 1)
                    cred[(o*NVC+v)*CRW +: CRW] <= cred[(o*NVC+v)*CRW +: CRW]
                        + (out_credit[o*NVC+v] ? 1 : 0)
                        - ((g_ok[o] && sel_v[g_i[o*3 +: 3]*VCW +: VCW] == v) ? 1 : 0);
            for (o = 0; o < 5; o = o + 1)
                if (g_ok[o]) begin
                    gi_ = g_i[o*3 +: 3];
                    gv_ = sel_v[gi_*VCW +: VCW];
                    idx = gi_*NVC + gv_;
                    gf  = front_bus[idx*FW +: FW];
                    out_flit[o*FW +: FW]  <= gf;
                    out_vc[o*VCW +: VCW]  <= gv_;
                    out_valid[o]          <= 1'b1;
                    rr1[gi_*VCW +: VCW]   <= (gv_ == NVC - 1) ? {VCW{1'b0}} : gv_ + 1'b1;
                    rr2[o*3 +: 3]         <= gi_;
                    // wormhole state
                    if (gf[DATAW] && !gf[DATAW+1]) begin               // head, not tail
                        in_pkt[idx] <= 1'b1; cur_route[idx*3 +: 3] <= o; own_v[o*NVC + gv_] <= 1'b1;
                    end
                    if (gf[DATAW+1] && !gf[DATAW]) begin               // tail (of a multi-flit packet)
                        in_pkt[idx] <= 1'b0; own_v[o*NVC + gv_] <= 1'b0;
                    end
                end
        end
    end
endmodule
