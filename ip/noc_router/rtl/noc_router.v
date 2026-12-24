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
    parameter TARGET = "FPGA",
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
    // Show-ahead FIFO: the oldest flit lives in the register `fr`, the rest in a small RAM.
    // `front` therefore comes straight from a flip-flop and the RAM read sits in front of
    // that register, not in the arbitration path.
    localparam PW = (DEPTH > 1) ? $clog2(DEPTH) : 1;
    reg [FW-1:0] mem [0:DEPTH-1];
    reg [PW-1:0] wp, rp;
    reg [PW:0]   mcnt;                 // flits in the RAM (not counting fr)
    reg [FW-1:0] fr;
    reg          fv;                   // fr holds a flit
    wire [PW+1:0] total = mcnt + fv;
    assign empty = ~fv;
    assign front = fr;
    wire mem_nonempty = (mcnt != 0);
    // The RAM write enable depends on `push` only (not on `pop`): a flit that bypasses the RAM
    // into `fr` is written there too, but the write pointer does not move, so it is overwritten.
    always @(posedge clk) if (push) mem[wp] <= din;
    always @(posedge clk) begin
        if (rst) begin wp <= 0; rp <= 0; mcnt <= 0; fv <= 1'b0; overflow <= 1'b0; end
        else begin
            if (push && total == DEPTH && !pop) overflow <= 1'b1;
            if (pop || !fv) begin
                // fr is being consumed (or empty): refill it
                if (mem_nonempty) begin
                    fr <= mem[rp]; fv <= 1'b1;
                    rp <= (rp == DEPTH - 1) ? {PW{1'b0}} : rp + 1'b1;
                    if (push) wp <= (wp == DEPTH - 1) ? {PW{1'b0}} : wp + 1'b1;
                    else mcnt <= mcnt - 1'b1;
                end else if (push) begin
                    fr <= din; fv <= 1'b1;
                end else begin
                    fv <= 1'b0;
                end
            end else if (push) begin
                wp <= (wp == DEPTH - 1) ? {PW{1'b0}} : wp + 1'b1;
                mcnt <= mcnt + 1'b1;
            end
        end
    end
endmodule

module noc_router #(
    parameter TARGET = "FPGA",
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
    // Each flit is stored together with its one-hot output port (the XY route is computed once,
    // on the way in), and each FIFO shows its oldest flit from a register.
    wire [NIN*FW-1:0] front_bus;
    wire [NIN*5-1:0]  rt_oh_bus;              // one-hot route stored with each front flit
    wire [NIN-1:0]    hd_nt, tl_nt;           // head-not-tail / tail-not-head of each front flit
    wire [NIN-1:0]    hd_any;                 // front flit is a head (single-flit packets included)
    wire [NIN-1:0]    empty_v, ovf_v;
    reg  [NIN-1:0]    pop_v;
    genvar gp, gv;
    generate
        for (gp = 0; gp < 5; gp = gp + 1) begin : g_p
            wire [FW-1:0] din_f = in_flit[gp*FW +: FW];
            wire [CW-1:0] ddx = din_f[0 +: CW], ddy = din_f[CW +: CW];
            wire [4:0] drt = (ddx > X_ID) ? 5'b00100 : (ddx < X_ID) ? 5'b10000 :
                             (ddy > Y_ID) ? 5'b00010 : (ddy < Y_ID) ? 5'b01000 : 5'b00001;   // E,W,N,S,L
            for (gv = 0; gv < NVC; gv = gv + 1) begin : g_v
                wire push = in_valid[gp] && (in_vc[gp*VCW +: VCW] == gv);
                wire [FW+4:0] front_r;
                noc_vc_fifo #(.TARGET(TARGET), .FW(FW+5), .DEPTH(DEPTH)) f (.clk(clk), .rst(rst), .push(push), .din({drt, din_f}),
                    .pop(pop_v[gp*NVC+gv]), .front(front_r), .empty(empty_v[gp*NVC+gv]),
                    .overflow(ovf_v[gp*NVC+gv]));
                assign front_bus[(gp*NVC+gv)*FW +: FW]   = front_r[FW-1:0];
                assign rt_oh_bus[(gp*NVC+gv)*5 +: 5]     = front_r[FW +: 5];
                assign hd_nt[gp*NVC+gv]  =  front_r[DATAW]   & ~front_r[DATAW+1];
                assign tl_nt[gp*NVC+gv]  =  front_r[DATAW+1] & ~front_r[DATAW];
                assign hd_any[gp*NVC+gv] =  front_r[DATAW];
            end
            assign overflow[gp] = |ovf_v[gp*NVC +: NVC];
        end
    endgenerate

    // ---------------- state ----------------
    reg [NIN-1:0]       in_pkt;                // head sent, tail not yet
    reg [NIN*5-1:0]     cur_oh;                // output of the packet in flight (one-hot)
    reg [NIN-1:0]       own_v;                 // output VC (o, v) is held by a packet; index o*NVC+v
    reg [NIN*CRW-1:0]   cred;                  // credits toward the receiver of output o, VC v
    reg [NIN-1:0]       cred_nz;               // cred != 0 (registered, keeps the compare off the critical path)
    reg [5*VCW-1:0]     rr1;
    reg [5*3-1:0]       rr2;

    // ---------------- allocation (combinational) ----------------
    reg [NIN-1:0]       elig;
    reg [4:0]           sel_ok;
    reg [5*VCW-1:0]     sel_v;
    reg [5*5-1:0]       sel_oh;                // output wanted by the VC chosen at each input port
    reg [4:0]           sel_hd, sel_tl;
    reg [5*FW-1:0]      sel_flit;
    reg [4:0]           g_ok;
    reg [5*5-1:0]       g_oh;                  // g_oh[o*5 + i]: output o granted to input port i
    reg [4:0]           in_gr;                 // input port i was granted some output
    integer i, v, o, k, idx, vv, ii;
    reg [4:0]           tgt, avail;
    reg                 e;

    always @* begin
        elig = 0; pop_v = 0;
        for (i = 0; i < 5; i = i + 1)
            for (v = 0; v < NVC; v = v + 1) begin
                idx = i*NVC + v;
                tgt = in_pkt[idx] ? cur_oh[idx*5 +: 5] : rt_oh_bus[idx*5 +: 5];
                for (o = 0; o < 5; o = o + 1)
                    avail[o] = cred_nz[o*NVC + v] & (in_pkt[idx] | ~own_v[o*NVC + v]);
                e = ~empty_v[idx] & (in_pkt[idx] | hd_any[idx]) & (|(tgt & avail));
                elig[idx] = e;
            end
        // stage 1: one VC per input port (round-robin)
        sel_ok = 0; sel_v = 0; sel_oh = 0; sel_hd = 0; sel_tl = 0; sel_flit = 0;
        for (i = 0; i < 5; i = i + 1)
            for (k = 1; k <= NVC; k = k + 1) begin
                vv = rr1[i*VCW +: VCW] + k; if (vv >= NVC) vv = vv - NVC;
                if (!sel_ok[i] && elig[i*NVC + vv]) begin
                    sel_ok[i] = 1'b1; sel_v[i*VCW +: VCW] = vv;
                    sel_oh[i*5 +: 5] = in_pkt[i*NVC+vv] ? cur_oh[(i*NVC+vv)*5 +: 5] : rt_oh_bus[(i*NVC+vv)*5 +: 5];
                    sel_hd[i] = hd_nt[i*NVC+vv]; sel_tl[i] = tl_nt[i*NVC+vv];
                    sel_flit[i*FW +: FW] = front_bus[(i*NVC+vv)*FW +: FW];
                end
            end
        // stage 2: one input per output port (round-robin)
        g_ok = 0; g_oh = 0;
        for (o = 0; o < 5; o = o + 1)
            for (k = 1; k <= 5; k = k + 1) begin
                ii = rr2[o*3 +: 3] + k; if (ii >= 5) ii = ii - 5;
                if (!g_ok[o] && sel_ok[ii] && sel_oh[ii*5 + o]) begin g_ok[o] = 1'b1; g_oh[o*5 + ii] = 1'b1; end
            end
        in_gr = 0;
        for (o = 0; o < 5; o = o + 1) in_gr = in_gr | g_oh[o*5 +: 5];
        for (i = 0; i < 5; i = i + 1)
            for (v = 0; v < NVC; v = v + 1)
                pop_v[i*NVC + v] = in_gr[i] & (sel_v[i*VCW +: VCW] == v);
    end

    // ---------------- state update ----------------
    integer si, so, sv, svv, sidx;
    reg [FW-1:0]  gf;
    reg [VCW-1:0] gv_;
    reg           ghd, gtl;
    reg [CRW-1:0] c_nxt;
    reg           sent, back;
    always @(posedge clk) begin
        if (rst) begin
            in_pkt <= 0; cur_oh <= 0; own_v <= 0; rr1 <= 0; rr2 <= 0;
            out_valid <= 0; out_flit <= 0; out_vc <= 0; in_credit <= 0;
            for (so = 0; so < 5; so = so + 1) for (sv = 0; sv < NVC; sv = sv + 1) cred[(so*NVC+sv)*CRW +: CRW] <= DEPTH;
            cred_nz <= {NIN{1'b1}};
        end else begin
            out_valid <= 0;
            in_credit <= pop_v;                                        // one credit per removed flit
            for (so = 0; so < 5; so = so + 1) begin
                // grant data for this output: AND-OR over the five input ports
                gf = 0; gv_ = 0; ghd = 1'b0; gtl = 1'b0;
                for (si = 0; si < 5; si = si + 1)
                    if (g_oh[so*5 + si]) begin
                        gf = gf | sel_flit[si*FW +: FW]; gv_ = gv_ | sel_v[si*VCW +: VCW];
                        ghd = ghd | sel_hd[si]; gtl = gtl | sel_tl[si];
                    end
                if (g_ok[so]) begin
                    out_flit[so*FW +: FW] <= gf;
                    out_vc[so*VCW +: VCW] <= gv_;
                    out_valid[so]         <= 1'b1;
                    rr2[so*3 +: 3]        <= (g_oh[so*5 + 0] ? 0 : g_oh[so*5 + 1] ? 1 : g_oh[so*5 + 2] ? 2 : g_oh[so*5 + 3] ? 3 : 4);
                    if (ghd) own_v[so*NVC + gv_] <= 1'b1;               // head, not tail
                    if (gtl) own_v[so*NVC + gv_] <= 1'b0;               // tail of a multi-flit packet
                end
                // credits: + returned by the receiver, - one per flit sent
                for (sv = 0; sv < NVC; sv = sv + 1) begin
                    sent = g_ok[so] && (gv_ == sv);
                    back = out_credit[so*NVC + sv];
                    c_nxt = cred[(so*NVC+sv)*CRW +: CRW] + (back ? 1 : 0) - (sent ? 1 : 0);
                    cred[(so*NVC+sv)*CRW +: CRW] <= c_nxt;
                    cred_nz[so*NVC + sv] <= (c_nxt != 0);
                end
            end
            // per input: round-robin pointer and wormhole state
            for (si = 0; si < 5; si = si + 1)
                if (in_gr[si]) begin
                    svv = sel_v[si*VCW +: VCW];
                    sidx = si*NVC + svv;
                    rr1[si*VCW +: VCW] <= (svv == NVC - 1) ? {VCW{1'b0}} : svv + 1;
                    if (sel_hd[si]) begin in_pkt[sidx] <= 1'b1; cur_oh[sidx*5 +: 5] <= sel_oh[si*5 +: 5]; end
                    if (sel_tl[si]) in_pkt[sidx] <= 1'b0;
                end
        end
    end
endmodule
