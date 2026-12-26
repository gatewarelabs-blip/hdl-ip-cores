// -----------------------------------------------------------------------------
// Performance bench (not a pass/fail test): 4x4 mesh, uniform random destinations,
// 4-flit packets, sinks always ready. Class 1 offers a fixed light load, class 0 the
// rest. Latency is counted from packet creation (source queueing included) to the
// tail flit leaving the fabric; only packets created in the measurement window count.
//   vvp perf.vvp +bg=300 +fg=50     (offered load in flits per node per 1000 clocks)
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module perf_noc_fabric;
    localparam W = 4, H = 4, N = W * H, NCLS = 2, NVC = 2, DEPTH = 4, FW = 34, LEN = 4;
    localparam QD = 4096, WARM = 1500, MEAS = 6000;
    reg clk = 0, rst = 1;
    always #5 clk = ~clk;

    reg  [N*FW-1:0]  s_flit = 0;
    reg  [N-1:0]     s_valid = 0, s_vc = 0;
    reg  [N*NVC-1:0] m_credit = 0;
    wire [N*NVC-1:0] s_credit;
    wire [N*FW-1:0]  m_flit;
    wire [N-1:0]     m_valid, m_vc, ovf;

    noc_fabric #(.W(W), .H(H), .NCLS(NCLS), .VPC(1), .DEPTH(DEPTH)) dut (
        .clk(clk), .rst(rst), .s_flit(s_flit), .s_valid(s_valid), .s_vc(s_vc), .s_credit(s_credit),
        .m_flit(m_flit), .m_valid(m_valid), .m_vc(m_vc), .m_credit(m_credit), .overflow(ovf));

    reg [31:0] qt [0:N*NVC*QD-1];         // creation time
    reg [7:0]  qd [0:N*NVC*QD-1];         // destination
    integer head [0:N*NVC-1], tail [0:N*NVC-1], sent [0:N*NVC-1], cred [0:N*NVC-1], last [0:N-1];
    integer bg, fg, seed, cyc, n, v, k, i, idx, q, t0;
    integer lat_sum [0:1], lat_cnt [0:1], lat_max [0:1], flits [0:1];
    reg [N-1:0] sv_n;
    reg [N*NVC-1:0] mc_n;
    reg [31:0] pl;
    reg hd, tl, done1;

    initial begin
        if (!$value$plusargs("bg=%d", bg)) bg = 100;
        if (!$value$plusargs("fg=%d", fg)) fg = 50;
        seed = 7; cyc = 0;
        for (i = 0; i < N*NVC; i = i + 1) begin head[i] = 0; tail[i] = 0; sent[i] = 0; cred[i] = DEPTH; end
        for (i = 0; i < N; i = i + 1) last[i] = 0;
        for (i = 0; i < 2; i = i + 1) begin lat_sum[i] = 0; lat_cnt[i] = 0; lat_max[i] = 0; flits[i] = 0; end
        repeat (5) @(posedge clk);
        rst <= 0;
        repeat (WARM + MEAS + 3000) @(posedge clk);
        $display("PERF bg=%0d fg=%0d acc0=%0d acc1=%0d lat0=%0d lat1=%0d max0=%0d max1=%0d n0=%0d n1=%0d", bg, fg,
                 flits[0] * 1000 / (N * MEAS), flits[1] * 1000 / (N * MEAS),
                 lat_cnt[0] ? lat_sum[0] / lat_cnt[0] : 0, lat_cnt[1] ? lat_sum[1] / lat_cnt[1] : 0,
                 lat_max[0], lat_max[1], lat_cnt[0], lat_cnt[1]);
        $finish;
    end

    always @(posedge clk) if (!rst) begin
        cyc = cyc + 1;
        for (i = 0; i < N*NVC; i = i + 1) if (s_credit[i]) cred[i] = cred[i] + 1;
        mc_n = 0;
        for (n = 0; n < N; n = n + 1) if (m_valid[n]) begin
            v = m_vc[n];
            mc_n[n*NVC+v] = 1'b1;
            if (cyc >= WARM && cyc < WARM + MEAS) flits[v] = flits[v] + 1;
            if (m_flit[n*FW+33]) begin                // tail carries the creation time
                t0 = m_flit[n*FW +: 24];
                if (t0 >= WARM && t0 < WARM + MEAS) begin
                    lat_sum[v] = lat_sum[v] + (cyc - t0); lat_cnt[v] = lat_cnt[v] + 1;
                    if (cyc - t0 > lat_max[v]) lat_max[v] = cyc - t0;
                end
            end
        end
        m_credit <= mc_n;
        sv_n = 0;
        for (n = 0; n < N; n = n + 1) begin
            for (v = 0; v < NVC; v = v + 1) begin
                idx = n*NVC + v;
                if (({$random(seed)} % (1000 * LEN)) < (v ? fg : bg) && tail[idx] - head[idx] < QD) begin
                    qt[idx*QD + tail[idx] % QD] = cyc;
                    qd[idx*QD + tail[idx] % QD] = {$random(seed)} % N;
                    tail[idx] = tail[idx] + 1;
                end
            end
            // one flit per node per clock, high class first
            done1 = 0;
            for (k = NVC - 1; k >= 0; k = k - 1) begin
                idx = n*NVC + k;
                if (!done1 && head[idx] != tail[idx] && cred[idx] != 0) begin
                    q = idx*QD + head[idx] % QD;
                    hd = (sent[idx] == 0); tl = (sent[idx] == LEN - 1);
                    pl = hd ? (((qd[q] / W) << 4) | (qd[q] % W)) : qt[q];
                    s_flit[n*FW +: FW] <= {tl, hd, pl};
                    s_vc[n] <= k;
                    sv_n[n] = 1'b1; done1 = 1;
                    cred[idx] = cred[idx] - 1;
                    sent[idx] = sent[idx] + 1;
                    if (tl) begin sent[idx] = 0; head[idx] = head[idx] + 1; end
                end
            end
        end
        s_valid <= sv_n;
    end
endmodule
