// -----------------------------------------------------------------------------
// Self-checking testbench for noc_fabric.
//
//  fab_env builds one fabric with a traffic source and a sink per node and checks:
//   * every packet arrives exactly once, at the right node, on the VC it was sent on
//   * flits arrive in order with the right length (no interleaving inside a VC)
//   * packets of one (source, destination, VC) stream arrive in the order sent
//   * nothing leaves the mesh, no FIFO overflows, nothing deadlocks or gets lost
//  Sinks return credits after random stalls. HOT=1 sends everything to node 0.
//  GEN > 0 ignores NPKT and generates traffic for GEN clocks (saturation tests).
//
//  The top runs random traffic on four configurations, then checks the QoS claims:
//  priority lowers high-class latency under a hot spot, and STARVE_LIMIT keeps the low
//  class moving while the high class floods (it starves without it).
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module fab_env #(
    parameter W = 3, parameter H = 3, parameter NCLS = 2, parameter VPC = 1, parameter DEPTH = 4,
    parameter STARVE = 64, parameter NPKT = 100, parameter GEN = 0, parameter HOT = 0,
    parameter MAXLEN = 6, parameter STALL = 30, parameter INJ = 70, parameter SEED = 1
) (
    input  wire        clk,
    input  wire        rst,
    output reg         done,
    output reg  [31:0] errors
);
    localparam DATAW = 32, FW = DATAW + 2;
    localparam NVC = NCLS * VPC;
    localparam VCW = (NVC > 1) ? $clog2(NVC) : 1;
    localparam N = W * H;
    localparam MP = (GEN > 0) ? 4096 : NPKT;
    localparam TOT = N * MP;

    reg  [N*FW-1:0]   s_flit;
    reg  [N-1:0]      s_valid;
    reg  [N*VCW-1:0]  s_vc;
    reg  [N*NVC-1:0]  m_credit;
    wire [N*NVC-1:0]  s_credit;
    wire [N*FW-1:0]   m_flit;
    wire [N-1:0]      m_valid, ovf;
    wire [N*VCW-1:0]  m_vc;

    noc_fabric #(.W(W), .H(H), .DATAW(DATAW), .NCLS(NCLS), .VPC(VPC), .DEPTH(DEPTH), .STARVE_LIMIT(STARVE)) dut (
        .clk(clk), .rst(rst), .s_flit(s_flit), .s_valid(s_valid), .s_vc(s_vc), .s_credit(s_credit),
        .m_flit(m_flit), .m_valid(m_valid), .m_vc(m_vc), .m_credit(m_credit), .overflow(ovf));

    reg [7:0]  p_len [0:TOT-1];
    reg [15:0] p_dst [0:TOT-1];
    reg [7:0]  p_vc  [0:TOT-1];
    reg        p_done[0:TOT-1];
    reg [31:0] p_t   [0:TOT-1];

    reg [31:0] seq   [0:N-1];
    reg [7:0]  rrs   [0:N-1];
    reg        sa    [0:N*NVC-1];
    reg [31:0] spid  [0:N*NVC-1];
    reg [7:0]  ssent [0:N*NVC-1];
    reg [15:0] scr   [0:N*NVC-1];
    reg        ka    [0:N*NVC-1];
    reg [31:0] kpid  [0:N*NVC-1];
    reg [7:0]  kidx  [0:N*NVC-1];
    reg [15:0] pend  [0:N*NVC-1];
    reg [31:0] last  [0:N*N*NVC-1];          // last packet seq + 1 per (dst, src, vc)

    // results
    integer sent_pkts, delivered;
    integer cls_del [0:7];                   // packets delivered per class
    integer cls_del_gen [0:7];               // ... while traffic was still being generated
    integer cls_lat [0:7];                   // summed latency per class
    integer lat_sum, flits_out;

    integer seed, cyc, n, v, k, idxn, vv, x, y, c, idle, i;
    reg [31:0] rnd, dd, len, pid;
    reg [N-1:0]     sv_n;
    reg [N*NVC-1:0] mc_n;
    reg [FW-1:0]    fl;
    reg [DATAW-1:0] pl;
    reg             hd, tl, sent_flag, gen_on;
    reg [3:0]       dx, dy;

    task err(input [255:0] msg, input integer a);
        begin
            errors = errors + 1;
            if (errors <= 8) $display("  fab_env(%0dx%0d,c%0d,v%0d) ERROR: %0s (%0d) @cycle %0d", W, H, NCLS, VPC, msg, a, cyc);
        end
    endtask

    task finish_pkt(input integer id, input integer cls);
        integer src, sq, key;
        begin
            if (p_done[id]) err("duplicate packet", id);
            p_done[id] = 1; delivered = delivered + 1;
            cls_del[cls] = cls_del[cls] + 1; if (gen_on) cls_del_gen[cls] = cls_del_gen[cls] + 1;
            cls_lat[cls] = cls_lat[cls] + (cyc - p_t[id]); lat_sum = lat_sum + (cyc - p_t[id]);
            src = id / MP; sq = id % MP; key = (p_dst[id] * N + src) * NVC + p_vc[id];
            if (sq + 1 <= last[key]) err("stream reordered", id);
            last[key] = sq + 1;
        end
    endtask

    initial begin
        seed = SEED; cyc = 0; done = 0; errors = 0; sent_pkts = 0; delivered = 0; lat_sum = 0; flits_out = 0; idle = 0; gen_on = 1;
        for (i = 0; i < TOT; i = i + 1) begin p_done[i] = 0; p_len[i] = 0; p_dst[i] = 0; p_vc[i] = 0; p_t[i] = 0; end
        for (i = 0; i < N; i = i + 1) begin seq[i] = 0; rrs[i] = 0; end
        for (i = 0; i < N*NVC; i = i + 1) begin sa[i] = 0; spid[i] = 0; ssent[i] = 0; scr[i] = DEPTH; ka[i] = 0; kpid[i] = 0; kidx[i] = 0; pend[i] = 0; end
        for (i = 0; i < N*N*NVC; i = i + 1) last[i] = 0;
        for (i = 0; i < 8; i = i + 1) begin cls_del[i] = 0; cls_del_gen[i] = 0; cls_lat[i] = 0; end
        s_flit = 0; s_valid = 0; s_vc = 0; m_credit = 0;
    end

    always @(posedge clk) begin
        if (rst) begin
            s_valid <= 0; m_credit <= 0;
        end else if (!done) begin
            cyc = cyc + 1;
            gen_on = (GEN == 0) || (cyc < GEN);
            idle = idle + 1;
            for (i = 0; i < N*NVC; i = i + 1) if (s_credit[i]) scr[i] = scr[i] + 1;

            // sinks
            for (n = 0; n < N; n = n + 1) if (m_valid[n]) begin
                fl = m_flit[n*FW +: FW];
                v  = m_vc[n*VCW +: VCW];
                hd = fl[DATAW]; tl = fl[DATAW+1]; pl = fl[DATAW-1:0];
                flits_out = flits_out + 1; idle = 0;
                if (v >= NVC) err("bad VC", v);
                else begin
                    idxn = n*NVC + v; c = v / VPC;
                    pend[idxn] = pend[idxn] + 1;
                    if (hd) begin
                        if (ka[idxn]) err("head inside a packet", n);
                        pid = pl[DATAW-1:8];
                        if (pid >= TOT) err("pid out of range", pid);
                        else begin
                            x = n % W; y = n / W;
                            if (pl[3:0] != x || pl[7:4] != y || p_dst[pid] != n) err("wrong node", pid);
                            if (p_vc[pid] != v) err("packet changed VC", pid);
                            if (tl) begin
                                if (p_len[pid] != 1) err("bad single-flit packet", pid);
                                finish_pkt(pid, c);
                            end else begin ka[idxn] = 1; kpid[idxn] = pid; kidx[idxn] = 1; end
                        end
                    end else begin
                        if (!ka[idxn]) err("body flit outside a packet", n);
                        else begin
                            pid = kpid[idxn];
                            if (pl[23:0] != pid[23:0] || pl[31:24] != kidx[idxn]) err("flit out of order", pid);
                            kidx[idxn] = kidx[idxn] + 1;
                            if (tl) begin
                                if (kidx[idxn] != p_len[pid]) err("length mismatch", pid);
                                finish_pkt(pid, c); ka[idxn] = 0;
                            end
                        end
                    end
                end
            end
            mc_n = 0;
            for (i = 0; i < N*NVC; i = i + 1) begin
                rnd = $random(seed);
                if (pend[i] != 0 && (rnd % 100) >= STALL) begin mc_n[i] = 1'b1; pend[i] = pend[i] - 1; end
            end
            m_credit <= mc_n;

            // monitors: edge ports must stay silent, FIFOs must not overflow
            for (n = 0; n < N; n = n + 1) begin
                x = n % W; y = n / W;
                if ((dut.o_valid[n*5+1] && y >= H - 1) || (dut.o_valid[n*5+2] && x >= W - 1) ||
                    (dut.o_valid[n*5+3] && y == 0)     || (dut.o_valid[n*5+4] && x == 0)) err("flit left the mesh", n);
                if (ovf[n]) err("FIFO overflow", n);
            end

            // sources
            sv_n = 0;
            for (n = 0; n < N; n = n + 1) begin
                for (v = 0; v < NVC; v = v + 1) begin
                    idxn = n*NVC + v;
                    if (!sa[idxn] && seq[n] < MP && gen_on) begin
                        rnd = $random(seed);
                        if ((rnd % 100) < INJ) begin
                            pid = n*MP + seq[n]; seq[n] = seq[n] + 1; sent_pkts = sent_pkts + 1;
                            rnd = $random(seed); dd = HOT ? 0 : rnd % N;
                            rnd = $random(seed); len = 1 + (rnd % MAXLEN);
                            p_dst[pid] = dd; p_len[pid] = len; p_vc[pid] = v; p_t[pid] = cyc;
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
                        sv_n[n] = 1'b1; idle = 0;
                        scr[idxn] = scr[idxn] - 1;
                        ssent[idxn] = ssent[idxn] + 1;
                        if (tl) sa[idxn] = 0;
                        rrs[n] = (vv + 1) % NVC;
                        sent_flag = 1;
                    end
                end
            end
            s_valid <= sv_n;

            if (!gen_on || (GEN == 0 && sent_pkts == TOT))
                if (delivered == sent_pkts) done = 1;
            if (idle > 2000 && !done) begin
                err("deadlock or lost packet, undelivered", sent_pkts - delivered);
                done = 1;
            end
        end
    end
endmodule

module tb_noc_fabric;
    reg clk = 0, rst = 1;
    always #5 clk = ~clk;

    wire da, db, dc, dd, dh, dp, ds, dn;
    wire [31:0] ea, eb, ec, ed, eh, ep, es, en;

    // random traffic
    fab_env #(.W(3), .H(3), .NCLS(2), .VPC(1), .DEPTH(4), .NPKT(150), .SEED(11)) a (clk, rst, da, ea);
    fab_env #(.W(4), .H(3), .NCLS(4), .VPC(1), .DEPTH(3), .NPKT(100), .MAXLEN(7), .STALL(20), .INJ(100), .SEED(22)) b (clk, rst, db, eb);
    fab_env #(.W(2), .H(2), .NCLS(2), .VPC(2), .DEPTH(2), .NPKT(200), .MAXLEN(5), .STALL(50), .INJ(90), .STARVE(8), .SEED(33)) c (clk, rst, dc, ec);
    fab_env #(.W(4), .H(1), .NCLS(1), .VPC(2), .DEPTH(5), .NPKT(200), .MAXLEN(9), .SEED(44)) d (clk, rst, dd, ed);
    // QoS: hot spot at node 0, both classes offered the same load
    fab_env #(.W(3), .H(3), .NCLS(2), .GEN(6000), .HOT(1), .STALL(0), .INJ(12), .STARVE(64), .SEED(55)) h (clk, rst, dh, eh);
    // QoS: both classes flood the hot spot
    fab_env #(.W(3), .H(3), .NCLS(2), .GEN(6000), .HOT(1), .STALL(0), .INJ(100), .STARVE(32), .SEED(66)) s (clk, rst, ds, es);
    fab_env #(.W(3), .H(3), .NCLS(2), .GEN(6000), .HOT(1), .STALL(0), .INJ(100), .STARVE(0),  .SEED(66)) np (clk, rst, dn, en);
    assign dp = 1'b1;
    assign ep = 0;

    integer cycles = 0, fail = 0, total;
    initial begin
        repeat (5) @(posedge clk);
        rst <= 0;
        while (!(da && db && dc && dd && dh && ds && dn) && cycles < 300000) begin @(posedge clk); cycles = cycles + 1; end
        if (!(da && db && dc && dd && dh && ds && dn)) begin fail = 1; $display("  timeout"); end
        if (ea + eb + ec + ed + eh + es + en != 0) fail = 1;

        $display("  hot spot latency: high class %0d, low class %0d cycles", h.cls_lat[1] / h.cls_del[1], h.cls_lat[0] / h.cls_del[0]);
        if (h.cls_lat[1] / h.cls_del[1] >= h.cls_lat[0] / h.cls_del[0]) begin fail = 1; $display("  priority did not lower latency"); end
        $display("  flood, STARVE_LIMIT=32: low class delivered %0d, high %0d", s.cls_del_gen[0], s.cls_del_gen[1]);
        $display("  flood, STARVE_LIMIT=0 : low class delivered %0d, high %0d", np.cls_del_gen[0], np.cls_del_gen[1]);
        if (s.cls_del_gen[0] < 40) begin fail = 1; $display("  low class starved despite STARVE_LIMIT"); end
        if (s.cls_del_gen[0] < 4 * np.cls_del_gen[0]) begin fail = 1; $display("  anti-starvation made no difference"); end

        total = a.delivered + b.delivered + c.delivered + d.delivered + h.delivered + s.delivered + np.delivered;
        if (fail) $display("TEST FAILED (noc_fabric: errors %0d %0d %0d %0d %0d %0d %0d)", ea, eb, ec, ed, eh, es, en);
        else $display("TEST PASSED (noc_fabric: %0d packets over 7 fabrics, avg latency %0d / %0d / %0d / %0d cycles)",
                      total, a.lat_sum / a.delivered, b.lat_sum / b.delivered, c.lat_sum / c.delivered, d.lat_sum / d.delivered);
        $finish;
    end
endmodule
