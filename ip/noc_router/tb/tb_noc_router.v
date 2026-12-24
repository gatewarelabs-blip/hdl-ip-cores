// -----------------------------------------------------------------------------
// Self-checking testbench for noc_router: whole 2-D meshes of routers with random traffic.
//
//  noc_env builds a W x H mesh, one traffic source and one sink per node, and checks:
//   * every packet is delivered exactly once, to the right node, on the VC it was sent on
//   * flits of a packet arrive in order, with the right length (wormhole, no interleaving inside a VC)
//   * no flit ever leaves the mesh through a port that has no neighbour (XY routing stays inside)
//   * no input FIFO overflows (credit flow control holds) and nothing deadlocks
//  The sinks withhold credits at random (back-pressure), the sources send bursts of random length.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module noc_env #(
    parameter W = 3, parameter H = 3, parameter NVC = 2, parameter DEPTH = 4,
    parameter NPKT = 100, parameter MAXLEN = 6, parameter STALL = 30, parameter INJ = 70,
    parameter SEED = 1
) (
    input  wire        clk,
    input  wire        rst,
    output reg         done,
    output reg  [31:0] errors,
    output reg  [31:0] delivered,
    output reg  [31:0] lat_sum
);
    localparam CW = 4, DATAW = 32, FW = DATAW + 2;
    localparam VCW = (NVC > 1) ? $clog2(NVC) : 1;
    localparam N = W * H;
    localparam TOT = N * NPKT;

    // ---------------- mesh wiring ----------------
    wire [N*5*FW-1:0]  o_flit, i_flit;
    wire [N*5-1:0]     o_valid, i_valid;
    wire [N*5*VCW-1:0] o_vc, i_vc;
    wire [N*5*NVC-1:0] c_in, c_out;      // c_in: credit pulses from router input ports, c_out: credits into router output ports
    wire [N*5-1:0]     ovf;

    reg  [N*FW-1:0]    s_flit;
    reg  [N-1:0]       s_valid;
    reg  [N*VCW-1:0]   s_vc;
    reg  [N*NVC-1:0]   k_cred;

    genvar gr, gp;
    generate
        for (gr = 0; gr < N; gr = gr + 1) begin : g_r
            localparam X = gr % W;
            localparam Y = gr / W;
            noc_router #(.X_ID(X), .Y_ID(Y), .CW(CW), .DATAW(DATAW), .NVC(NVC), .DEPTH(DEPTH)) r (
                .clk(clk), .rst(rst),
                .in_flit(i_flit[gr*5*FW +: 5*FW]), .in_valid(i_valid[gr*5 +: 5]), .in_vc(i_vc[gr*5*VCW +: 5*VCW]),
                .in_credit(c_in[gr*5*NVC +: 5*NVC]),
                .out_flit(o_flit[gr*5*FW +: 5*FW]), .out_valid(o_valid[gr*5 +: 5]), .out_vc(o_vc[gr*5*VCW +: 5*VCW]),
                .out_credit(c_out[gr*5*NVC +: 5*NVC]), .overflow(ovf[gr*5 +: 5]));
            // local port
            assign i_flit [(gr*5)*FW +: FW]       = s_flit[gr*FW +: FW];
            assign i_valid[gr*5]                  = s_valid[gr];
            assign i_vc   [(gr*5)*VCW +: VCW]     = s_vc[gr*VCW +: VCW];
            assign c_out  [(gr*5)*NVC +: NVC]     = k_cred[gr*NVC +: NVC];
            // N(1) <-> S(3) of the neighbour above, E(2) <-> W(4) of the neighbour on the right, etc.
            for (gp = 1; gp <= 4; gp = gp + 1) begin : g_p
                localparam OPP = (gp == 1) ? 3 : (gp == 3) ? 1 : (gp == 2) ? 4 : 2;
                localparam HAS = (gp == 1) ? (Y < H - 1) : (gp == 3) ? (Y > 0) : (gp == 2) ? (X < W - 1) : (X > 0);
                localparam NB  = (gp == 1) ? gr + W : (gp == 3) ? gr - W : (gp == 2) ? gr + 1 : gr - 1;
                if (HAS) begin : nb
                    assign i_flit [(gr*5+gp)*FW +: FW]   = o_flit[(NB*5+OPP)*FW +: FW];
                    assign i_valid[gr*5+gp]              = o_valid[NB*5+OPP];
                    assign i_vc   [(gr*5+gp)*VCW +: VCW] = o_vc[(NB*5+OPP)*VCW +: VCW];
                    assign c_out  [(gr*5+gp)*NVC +: NVC] = c_in[(NB*5+OPP)*NVC +: NVC];
                end else begin : no_nb
                    assign i_flit [(gr*5+gp)*FW +: FW]   = {FW{1'b0}};
                    assign i_valid[gr*5+gp]              = 1'b0;
                    assign i_vc   [(gr*5+gp)*VCW +: VCW] = {VCW{1'b0}};
                    assign c_out  [(gr*5+gp)*NVC +: NVC] = {NVC{1'b0}};
                end
            end
        end
    endgenerate

    // ---------------- traffic bookkeeping ----------------
    reg [7:0]  p_len  [0:TOT-1];
    reg [15:0] p_dst  [0:TOT-1];
    reg [7:0]  p_vc   [0:TOT-1];
    reg        p_done [0:TOT-1];
    reg [31:0] p_t    [0:TOT-1];

    reg [31:0] seq   [0:N-1];
    reg [7:0]  rrs   [0:N-1];
    reg        sa    [0:N*NVC-1];            // source VC has a packet in progress
    reg [31:0] spid  [0:N*NVC-1];
    reg [7:0]  ssent [0:N*NVC-1];
    reg [15:0] scr   [0:N*NVC-1];            // credits for the router's local input
    reg        ka    [0:N*NVC-1];            // sink reassembly
    reg [31:0] kpid  [0:N*NVC-1];
    reg [7:0]  kidx  [0:N*NVC-1];
    reg [15:0] pend  [0:N*NVC-1];            // flits consumed, credit not yet returned

    integer seed;
    reg [31:0] rnd;
    reg [31:0] cyc;
    integer n, v, p, k, idxn, vv, x, y;
    reg [N-1:0]     sv_n;
    reg [N*NVC-1:0] kc_n;
    reg [FW-1:0]    fl;
    reg [DATAW-1:0] pl;
    reg [31:0]      pid, len, dd;
    reg             hd, tl, sent_flag, ex;
    reg [3:0]       dx, dy;

    task err(input [255:0] msg, input integer a);
        begin
            errors = errors + 1;
            if (errors <= 8) $display("  noc_env(%0dx%0d,vc%0d) ERROR: %0s (%0d) @cycle %0d", W, H, NVC, msg, a, cyc);
        end
    endtask

    initial begin
        seed = SEED; cyc = 0; done = 0; errors = 0; delivered = 0; lat_sum = 0;
        for (n = 0; n < TOT; n = n + 1) begin p_done[n] = 0; p_len[n] = 0; p_dst[n] = 0; p_vc[n] = 0; p_t[n] = 0; end
        for (n = 0; n < N; n = n + 1) begin seq[n] = 0; rrs[n] = 0; end
        for (n = 0; n < N*NVC; n = n + 1) begin sa[n] = 0; spid[n] = 0; ssent[n] = 0; scr[n] = DEPTH; ka[n] = 0; kpid[n] = 0; kidx[n] = 0; pend[n] = 0; end
        s_flit = 0; s_valid = 0; s_vc = 0; k_cred = 0;
    end

    always @(posedge clk) begin
        if (rst) begin
            s_valid <= 0; k_cred <= 0;
        end else begin
            cyc = cyc + 1;
            // ----- credits coming back from the routers' local input port -----
            for (n = 0; n < N; n = n + 1)
                for (v = 0; v < NVC; v = v + 1)
                    if (c_in[(n*5)*NVC + v]) scr[n*NVC+v] = scr[n*NVC+v] + 1;

            // ----- sinks: take flits from the routers' local output port -----
            for (n = 0; n < N; n = n + 1) begin
                if (o_valid[n*5]) begin
                    fl = o_flit[(n*5)*FW +: FW];
                    v  = o_vc[(n*5)*VCW +: VCW];
                    hd = fl[DATAW]; tl = fl[DATAW+1]; pl = fl[DATAW-1:0];
                    if (v >= NVC) err("sink: bad VC", v);
                    else begin
                        idxn = n*NVC + v;
                        pend[idxn] = pend[idxn] + 1;
                        if (hd) begin
                            if (ka[idxn]) err("head inside a packet on the same VC", n);
                            pid = pl[DATAW-1:8];
                            if (pid >= TOT) err("sink: pid out of range", pid);
                            else begin
                                x = n % W; y = n / W;
                                if (pl[3:0] != x || pl[7:4] != y || p_dst[pid] != n) err("delivered to the wrong node", pid);
                                if (p_vc[pid] != v) err("packet changed VC", pid);
                                if (tl) begin
                                    if (p_len[pid] != 1) err("single-flit packet but length != 1", pid);
                                    if (p_done[pid]) err("duplicate packet", pid);
                                    p_done[pid] = 1; delivered = delivered + 1; lat_sum = lat_sum + (cyc - p_t[pid]);
                                end else begin
                                    ka[idxn] = 1; kpid[idxn] = pid; kidx[idxn] = 1;
                                end
                            end
                        end else begin
                            if (!ka[idxn]) err("body/tail flit outside a packet", n);
                            else begin
                                pid = kpid[idxn];
                                if (pl[23:0] != pid[23:0] || pl[31:24] != kidx[idxn]) err("flit out of order / wrong packet", pid);
                                kidx[idxn] = kidx[idxn] + 1;
                                if (tl) begin
                                    if (kidx[idxn] != p_len[pid]) err("packet length mismatch", pid);
                                    if (p_done[pid]) err("duplicate packet", pid);
                                    p_done[pid] = 1; delivered = delivered + 1; lat_sum = lat_sum + (cyc - p_t[pid]);
                                    ka[idxn] = 0;
                                end
                            end
                        end
                    end
                end
            end
            // sinks return credits with random stalls (back-pressure)
            kc_n = 0;
            for (n = 0; n < N; n = n + 1)
                for (v = 0; v < NVC; v = v + 1) begin
                    rnd = $random(seed);
                    if (pend[n*NVC+v] != 0 && (rnd % 100) >= STALL) begin
                        kc_n[n*NVC+v] = 1'b1; pend[n*NVC+v] = pend[n*NVC+v] - 1;
                    end
                end
            k_cred <= kc_n;

            // ----- boundary / overflow monitors -----
            for (n = 0; n < N; n = n + 1) begin
                x = n % W; y = n / W;
                if (o_valid[n*5+1] && !(y < H - 1)) err("flit left the mesh (north)", n);
                if (o_valid[n*5+2] && !(x < W - 1)) err("flit left the mesh (east)", n);
                if (o_valid[n*5+3] && !(y > 0))     err("flit left the mesh (south)", n);
                if (o_valid[n*5+4] && !(x > 0))     err("flit left the mesh (west)", n);
                if (|ovf[n*5 +: 5]) err("input FIFO overflow", n);
            end

            // ----- sources -----
            sv_n = 0;
            for (n = 0; n < N; n = n + 1) begin
                for (v = 0; v < NVC; v = v + 1) begin
                    idxn = n*NVC + v;
                    if (!sa[idxn] && seq[n] < NPKT) begin
                        rnd = $random(seed);
                        if ((rnd % 100) < INJ) begin
                            pid = n*NPKT + seq[n]; seq[n] = seq[n] + 1;
                            rnd = $random(seed); dd = rnd % N;
                            rnd = $random(seed); len = 1 + (rnd % MAXLEN);
                            p_dst[pid] = dd; p_len[pid] = len; p_vc[pid] = v;
                            sa[idxn] = 1; spid[idxn] = pid; ssent[idxn] = 0;
                        end
                    end
                end
                sent_flag = 0;
                for (k = 0; k < NVC; k = k + 1) begin
                    vv = (rrs[n] + k) % NVC;
                    idxn = n*NVC + vv;
                    rnd = $random(seed);
                    if (!sent_flag && sa[idxn] && scr[idxn] != 0 && (rnd % 100) < INJ) begin
                        pid = spid[idxn]; len = p_len[pid];
                        hd = (ssent[idxn] == 0); tl = (ssent[idxn] == len - 1);
                        dd = p_dst[pid]; dx = dd % W; dy = dd / W;
                        if (hd) pl = {pid[23:0], dy, dx};
                        else    pl = {ssent[idxn], pid[23:0]};
                        s_flit[n*FW +: FW] <= {tl, hd, pl};
                        s_vc[n*VCW +: VCW] <= vv;
                        sv_n[n] = 1'b1;
                        if (hd) p_t[pid] = cyc;
                        scr[idxn] = scr[idxn] - 1;
                        ssent[idxn] = ssent[idxn] + 1;
                        if (tl) sa[idxn] = 0;
                        rrs[n] = (vv + 1) % NVC;
                        sent_flag = 1;
                    end
                end
            end
            s_valid <= sv_n;

            if (delivered == TOT) done = 1;
        end
    end
endmodule

module tb_noc_router;
    reg clk = 0, rst = 1;
    always #5 clk = ~clk;

    wire        da, db, dc;
    wire [31:0] ea, eb, ec, la, lb, lc, na, nb, nc;

    noc_env #(.W(3), .H(3), .NVC(2), .DEPTH(4), .NPKT(150), .MAXLEN(6), .STALL(30), .INJ(70),  .SEED(11)) env_a (clk, rst, da, ea, na, la);
    noc_env #(.W(2), .H(2), .NVC(1), .DEPTH(2), .NPKT(200), .MAXLEN(5), .STALL(50), .INJ(90),  .SEED(22)) env_b (clk, rst, db, eb, nb, lb);
    noc_env #(.W(4), .H(3), .NVC(3), .DEPTH(3), .NPKT(120), .MAXLEN(7), .STALL(20), .INJ(100), .SEED(33)) env_c (clk, rst, dc, ec, nc, lc);

    integer cycles = 0;
    initial begin
        repeat (5) @(posedge clk);
        rst <= 0;
        while (!(da && db && dc) && cycles < 400000 && (ea + eb + ec) == 0) begin @(posedge clk); cycles = cycles + 1; end
        repeat (20) @(posedge clk);
        if (ea != 0 || eb != 0 || ec != 0)
            $display("TEST FAILED (noc_router: %0d + %0d + %0d errors)", ea, eb, ec);
        else if (!(da && db && dc))
            $display("TEST FAILED (noc_router: timeout / deadlock; delivered %0d/%0d, %0d/%0d, %0d/%0d)", na, 9*150, nb, 4*200, nc, 12*120);
        else
            $display("TEST PASSED (noc_router: %0d packets over 3 meshes, avg latency %0d / %0d / %0d cycles)",
                     na + nb + nc, la/na, lb/nb, lc/nc);
        $finish;
    end
endmodule
