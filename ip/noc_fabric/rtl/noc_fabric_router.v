// -----------------------------------------------------------------------------
// noc_fabric_router (BASIC) : 5-port wormhole router with priority classes.
// Builds on noc_router: same flit format, port numbers, XY routing and credit protocol.
// What changes:
//   * VCs are grouped into NCLS priority classes, VPC VCs each: class = vc / VPC.
//     Each class has its own buffers, so a stalled class never occupies another's.
//   * A single allocation stage per output over all 5*NVC input VCs: round-robin inside
//     each class, strict priority between classes (highest class number wins).
//     Several VCs of one input port may send in the same clock to different outputs.
//   * STARVE_LIMIT: a class that has had a sendable flit and lost for this many clocks
//     in a row (per output) is served once ahead of higher classes. 0 = pure priority.
//
// Ports 0..4 = LOCAL, NORTH (+y), EAST (+x), SOUTH (-y), WEST (-x).
// Flit = {tail, head, payload}; head payload[CW-1:0] = dest_x, [2*CW-1:CW] = dest_y.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module noc_fabric_router #(
    parameter TARGET       = "FPGA",
    parameter X_ID         = 0,
    parameter Y_ID         = 0,
    parameter CW           = 4,
    parameter DATAW        = 32,
    parameter NCLS         = 2,          // priority classes (>= 1)
    parameter VPC          = 1,          // virtual channels per class (>= 1)
    parameter DEPTH        = 4,          // flits of buffering per port and VC
    parameter STARVE_LIMIT = 64,
    localparam NVC = NCLS * VPC,
    localparam VCW = (NVC > 1) ? $clog2(NVC) : 1,
    localparam FW  = DATAW + 2
) (
    input  wire              clk,
    input  wire              rst,
    input  wire [5*FW-1:0]   in_flit,
    input  wire [4:0]        in_valid,
    input  wire [5*VCW-1:0]  in_vc,
    output reg  [5*NVC-1:0]  in_credit,
    output reg  [5*FW-1:0]   out_flit,
    output reg  [4:0]        out_valid,
    output reg  [5*VCW-1:0]  out_vc,
    input  wire [5*NVC-1:0]  out_credit,
    output wire [4:0]        overflow
);
    localparam NIN = 5 * NVC;
    localparam NR  = 5 * VPC;                                   // requesters per class
    localparam CRW = $clog2(DEPTH + 1);
    localparam SW  = (STARVE_LIMIT > 1) ? $clog2(STARVE_LIMIT + 1) : 1;

    // ---------------- input FIFOs (route computed on the way in) ----------------
    wire [NIN*FW-1:0] front_bus;
    wire [NIN*5-1:0]  rt_bus;
    wire [NIN-1:0]    empty_v, ovf_v;
    genvar gp, gv;
    generate
        for (gp = 0; gp < 5; gp = gp + 1) begin : g_p
            wire [FW-1:0] din_f = in_flit[gp*FW +: FW];
            wire [CW-1:0] ddx = din_f[0 +: CW], ddy = din_f[CW +: CW];
            wire [4:0] drt = (ddx > X_ID) ? 5'b00100 : (ddx < X_ID) ? 5'b10000 :
                             (ddy > Y_ID) ? 5'b00010 : (ddy < Y_ID) ? 5'b01000 : 5'b00001;
            for (gv = 0; gv < NVC; gv = gv + 1) begin : g_v
                wire push = in_valid[gp] && (in_vc[gp*VCW +: VCW] == gv);
                wire [FW+4:0] q;
                noc_fabric_fifo #(.TARGET(TARGET), .FW(FW+5), .DEPTH(DEPTH)) f (
                    .clk(clk), .rst(rst), .push(push), .din({drt, din_f}), .pop(pop_v[gp*NVC+gv]),
                    .front(q), .empty(empty_v[gp*NVC+gv]), .overflow(ovf_v[gp*NVC+gv]));
                assign front_bus[(gp*NVC+gv)*FW +: FW] = q[FW-1:0];
                assign rt_bus[(gp*NVC+gv)*5 +: 5]      = q[FW +: 5];
            end
            assign overflow[gp] = |ovf_v[gp*NVC +: NVC];
        end
    endgenerate

    // ---------------- per input VC: what is waiting and where it wants to go -----
    // Written as one small block per input VC and per output so that each arbiter only
    // re-evaluates when its own requests change (faster simulation, same hardware).
    wire [NIN-1:0]    in_pkt;            // head sent, tail not yet
    wire [NIN-1:0]    has;               // a flit that may ask for an output is waiting
    wire [NIN*5-1:0]  tgt;               // the output it asks for (one-hot)
    wire [NIN-1:0]    own;               // output VC (o,v) held by a packet: index o*NVC+v
    wire [NIN-1:0]    cred_nz;
    wire [NIN*5-1:0]  gnt;               // gnt[o*NIN + idx]: output o takes a flit from input VC idx
    wire [NIN-1:0]    pop_v;

    genvar gi, go, gc, gj, gq;
    generate
        for (gi = 0; gi < NIN; gi = gi + 1) begin : g_in
            reg       busy;
            reg [4:0] rt;
            wire      head = front_bus[gi*FW + DATAW];
            wire      tail = front_bus[gi*FW + DATAW + 1];
            assign in_pkt[gi]  = busy;
            assign has[gi]     = ~empty_v[gi] & (busy | head);
            assign tgt[gi*5 +: 5] = busy ? rt : rt_bus[gi*5 +: 5];
            assign pop_v[gi]   = gnt[0*NIN+gi] | gnt[1*NIN+gi] | gnt[2*NIN+gi] | gnt[3*NIN+gi] | gnt[4*NIN+gi];
            always @(posedge clk) begin
                if (rst) begin busy <= 1'b0; rt <= 5'b0; end
                else if (pop_v[gi]) begin
                    if (head) rt <= rt_bus[gi*5 +: 5];
                    busy <= ~tail;
                end
            end
        end
    endgenerate
    always @(posedge clk) if (rst) in_credit <= 0; else in_credit <= pop_v;   // one credit per removed flit

    // ---------------- one allocation and output stage per port ----------------
    generate
        for (go = 0; go < 5; go = go + 1) begin : g_out
            wire [NIN-1:0]  want;                      // input VCs that can send here now
            wire [NCLS-1:0] any_c;                     // classes with at least one of them
            wire [NCLS-1:0] urgent;                    // class has waited STARVE_LIMIT clocks
            reg  [NCLS-1:0] win;                       // class granted this clock (one-hot)
            wire            send = |any_c;

            for (gq = 0; gq < NIN; gq = gq + 1) begin : g_w
                assign want[gq] = has[gq] & tgt[gq*5 + go] & cred_nz[go*NVC + (gq % NVC)] &
                                  (in_pkt[gq] | ~own[go*NVC + (gq % NVC)]);
            end

            // round-robin inside each class
            for (gc = 0; gc < NCLS; gc = gc + 1) begin : g_cls
                wire [NR-1:0] r;
                reg  [NR-1:0] mask;
                for (gj = 0; gj < NR; gj = gj + 1) begin : g_req
                    localparam IDX = (gj / VPC) * NVC + gc * VPC + (gj % VPC);
                    assign r[gj] = want[IDX];
                    assign gnt[go*NIN + IDX] = win[gc] & g[gj];
                end
                wire [NR-1:0] m = r & mask;
                wire [NR-1:0] s = (m != 0) ? m : r;
                wire [NR-1:0] g = s & (~s + 1'b1);     // lowest set bit
                assign any_c[gc] = |r;
                always @(posedge clk)                   // next time start just above the winner
                    if (rst) mask <= 0;
                    else if (win[gc]) mask <= ~(g | (g - 1'b1));
            end

            // strict priority between classes, urgent (starved) classes first
            reg [NCLS-1:0] cand;
            integer pc;
            always @* begin
                cand = ((any_c & urgent) != 0) ? (any_c & urgent) : any_c;
                win = 0;
                for (pc = 0; pc < NCLS; pc = pc + 1)
                    if (cand[pc]) begin win = 0; win[pc] = 1'b1; end
            end

            // anti-starvation
            if (STARVE_LIMIT > 0 && NCLS > 1) begin : g_starve
                for (gc = 0; gc < NCLS; gc = gc + 1) begin : g_age
                    reg [SW-1:0] cnt;
                    reg          urg;
                    assign urgent[gc] = urg;
                    always @(posedge clk) begin
                        if (rst || win[gc]) begin cnt <= 0; urg <= 1'b0; end
                        else if (any_c[gc] && !urg) begin
                            cnt <= cnt + 1'b1;
                            urg <= (cnt >= STARVE_LIMIT - 1);
                        end
                    end
                end
            end else begin : g_nostarve
                assign urgent = {NCLS{1'b0}};
            end

            // data mux
            reg [FW-1:0]  gf;
            reg [VCW-1:0] gvc;
            integer mi;
            always @* begin
                gf = 0; gvc = 0;
                for (mi = 0; mi < NIN; mi = mi + 1)
                    if (gnt[go*NIN + mi]) begin
                        gf  = gf | front_bus[mi*FW +: FW];
                        gvc = gvc | (mi % NVC);
                    end
            end

            always @(posedge clk) begin
                if (rst) begin out_valid[go] <= 1'b0; out_flit[go*FW +: FW] <= 0; out_vc[go*VCW +: VCW] <= 0; end
                else begin
                    out_valid[go] <= send;
                    if (send) begin out_flit[go*FW +: FW] <= gf; out_vc[go*VCW +: VCW] <= gvc; end
                end
            end

            // output VC ownership (wormhole) and downstream credits
            for (gc = 0; gc < NVC; gc = gc + 1) begin : g_vc
                reg           held;
                reg           nz;
                reg [CRW-1:0] cred;
                wire          sent = send && (gvc == gc);
                wire [CRW-1:0] cn = cred + (out_credit[go*NVC+gc] ? 1'b1 : 1'b0) - (sent ? 1'b1 : 1'b0);
                assign own[go*NVC + gc]     = held;
                assign cred_nz[go*NVC + gc] = nz;
                always @(posedge clk) begin
                    if (rst) begin held <= 1'b0; cred <= DEPTH; nz <= 1'b1; end
                    else begin
                        cred <= cn;
                        nz   <= (cn != 0);
                        if (sent && gf[DATAW+1])  held <= 1'b0;
                        else if (sent && gf[DATAW]) held <= 1'b1;
                    end
                end
            end
        end
    endgenerate
endmodule
