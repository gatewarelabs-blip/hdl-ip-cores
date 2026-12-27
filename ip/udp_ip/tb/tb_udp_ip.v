`timescale 1ns/1ps
// A simulated host talks to udp_ip. Every frame the core sends is compared byte for
// byte with frames built in Python (gen_ref.py), with random MAC back-pressure.
module tb_udp_ip;
    reg clk = 0, rst = 1;
    always #4 clk = ~clk;
    udp_ref_vectors v();

    localparam [47:0] LMAC = 48'h02000000AA01;
    localparam [31:0] LIP = 32'hC0A8010A, HIP = 32'hC0A80114, XIP = 32'hC0A8011E, DEAD = 32'hC0A80163;

    reg  [7:0]  rx_tdata = 0;
    reg         rx_tvalid = 0, rx_tlast = 0, rx_tuser = 0, tx_tready = 0;
    wire [7:0]  tx_tdata;
    wire        tx_tvalid, tx_tlast, tx_tuser;
    reg  [7:0]  s_tdata = 0;
    reg         s_tvalid = 0, s_tlast = 0;
    wire        s_tready, drop;
    reg  [31:0] s_ip = 0;
    reg  [15:0] s_sport = 0, s_dport = 0, s_len = 0;
    wire [7:0]  m_tdata;
    wire        m_tvalid, m_tlast, m_tuser;
    wire [31:0] m_ip;
    wire [15:0] m_sport, m_dport, m_len;

    udp_ip #(.ARP_TIMEOUT(3000)) dut (
        .clk(clk), .rst(rst), .local_mac(LMAC), .local_ip(LIP),
        .rx_tdata(rx_tdata), .rx_tvalid(rx_tvalid), .rx_tlast(rx_tlast), .rx_tuser(rx_tuser),
        .tx_tdata(tx_tdata), .tx_tvalid(tx_tvalid), .tx_tready(tx_tready), .tx_tlast(tx_tlast), .tx_tuser(tx_tuser),
        .s_udp_tdata(s_tdata), .s_udp_tvalid(s_tvalid), .s_udp_tready(s_tready), .s_udp_tlast(s_tlast),
        .s_udp_dst_ip(s_ip), .s_udp_src_port(s_sport), .s_udp_dst_port(s_dport), .s_udp_len(s_len),
        .udp_tx_drop(drop),
        .m_udp_tdata(m_tdata), .m_udp_tvalid(m_tvalid), .m_udp_tlast(m_tlast), .m_udp_tuser(m_tuser),
        .m_udp_src_ip(m_ip), .m_udp_src_port(m_sport), .m_udp_dst_port(m_dport), .m_udp_len(m_len),
        .rx_st_valid(rx_st_valid), .rx_st_code(rx_st_code), .ip_conflict(ip_conflict), .arp_rejected(arp_rejected));

    wire       rx_st_valid, ip_conflict, arp_rejected;
    wire [3:0] rx_st_code;
    integer errors = 0, drops = 0;
    task fail(input [255:0] msg);
        begin errors = errors + 1; if (errors < 20) $display("ERROR @%0t: %0s", $time, msg); end
    endtask

    // ---- check frames from the core against the expected queue
    // verdicts: exactly one per frame; directed frames also check the code
    integer sent_frames = 0, verdicts = 0, rejected = 0, conflicts = 0, fseed = 77, want = -1;
    integer deliver_ok = 0, outputs = 0;
    reg     fuzzing = 0, fuzz_on = 0;
    always @(posedge clk) begin
        if (rx_st_valid) begin
            verdicts = verdicts + 1;
            if (!fuzzing && rx_st_code !== want) begin fail("verdict code"); $display("  got %0d exp %0d", rx_st_code, want); end
            if (rx_st_code == 0 || rx_st_code == 3 || rx_st_code == 9 || rx_st_code == 12) deliver_ok = deliver_ok + 1;
        end
        if (m_tvalid && m_tlast) outputs = outputs + 1;
        if (arp_rejected) rejected = rejected + 1;
        if (ip_conflict) conflicts = conflicts + 1;
    end

    // random damaged frames: every one must still give exactly one verdict
    task fuzz(input integer count);
        integer f, i, k, len, pos;
        reg [7:0] flip;
        begin
            for (f = 0; f < count; f = f + 1) begin
                case ({$random(fseed)} % 6)
                    0: k = v.H_ARPREQ; 1: k = v.H_PING0; 2: k = v.H_ETYPE; 3: k = v.H_PROTO;
                    4: k = v.H_SPOOF_REQ; default: k = v.H_UDP5;
                endcase
                len = v.len[k];
                if (({$random(fseed)} % 4) == 0) len = 1 + ({$random(fseed)} % len);
                pos = {$random(fseed)} % ((len < 48) ? len : 48);
                flip = (({$random(fseed)} % 3) == 0) ? 8'h00 : (8'h01 << ({$random(fseed)} % 8));
                for (i = 0; i < len; i = i + 1) begin
                    @(negedge clk); rx_tvalid = 1; rx_tlast = (i == len - 1);
                    rx_tdata = v.mem[v.start[k] + i] ^ ((i == pos) ? flip : 8'h00);
                end
                @(negedge clk); rx_tvalid = 0; rx_tlast = 0;
                repeat (12) @(negedge clk);
                sent_frames = sent_frames + 1;
            end
        end
    endtask

    integer exp_q [0:63];
    integer exp_wr = 0, exp_rd = 0, tn = 0, seed = 5;
    always @(negedge clk) tx_tready <= ($random(seed) & 3) != 0;
    always @(posedge clk) begin
        if (drop) drops = drops + 1;
        if (tx_tvalid && tx_tready && !fuzzing) begin
            if (exp_rd >= exp_wr) fail("unexpected frame");
            else begin
                if (tx_tdata !== v.mem[v.start[exp_q[exp_rd]] + tn]) begin
                    fail("tx byte");
                    if (errors < 6) $display("  frame %0d byte %0d got %h exp %h", exp_q[exp_rd], tn, tx_tdata, v.mem[v.start[exp_q[exp_rd]] + tn]);
                end
                if (tx_tuser) fail("tx tuser");
                if (tx_tlast) begin
                    if (tn + 1 != v.len[exp_q[exp_rd]]) fail("tx length");
                    exp_rd = exp_rd + 1;
                end
            end
            tn = tx_tlast ? 0 : tn + 1;
        end
    end
    task expect_frame(input integer k); begin exp_q[exp_wr] = k; exp_wr = exp_wr + 1; end endtask
    task wait_frames; begin wait (exp_rd == exp_wr); repeat (10) @(negedge clk); end endtask

    // ---- check received datagrams
    integer rx_exp = 0, rn = 0, got = 0, got_bad = 0, rx_sport = 0;
    reg     rx_check = 0;
    always @(posedge clk) if (m_tvalid && !fuzzing) begin
        if (!rx_check) fail("unexpected datagram");
        else begin
            if (m_tdata !== v.mem[v.start[rx_exp] + rn]) fail("rx payload");
            if (m_ip !== HIP || m_sport !== rx_sport || m_dport !== rx_sport + 1000 || m_len !== v.len[rx_exp])
                fail("rx header fields");
        end
        rn = rn + 1;
        if (m_tlast) begin
            if (rx_check && rn != v.len[rx_exp]) fail("rx length");
            got = got + 1; if (m_tuser) got_bad = got_bad + 1;
            rn = 0;
        end
    end

    task host(input integer k, input err);
        integer i;
        begin
            for (i = 0; i < v.len[k]; i = i + 1) begin
                @(negedge clk); rx_tvalid = 1; rx_tdata = v.mem[v.start[k] + i];
                rx_tlast = (i == v.len[k] - 1); rx_tuser = err && rx_tlast;
            end
            @(negedge clk); rx_tvalid = 0; rx_tlast = 0; rx_tuser = 0;
            sent_frames = sent_frames + 1;
            repeat (12) @(negedge clk);
        end
    endtask

    task app(input integer k, input [31:0] dip, input [15:0] sp, input [15:0] dp);
        integer i;
        begin
            i = 0;
            while (i < v.len[k]) begin
                @(negedge clk); s_tvalid = 1; s_tdata = v.mem[v.start[k] + i]; s_tlast = (i == v.len[k] - 1);
                s_ip = dip; s_sport = sp; s_dport = dp; s_len = v.len[k];
                #1; if (s_tready) i = i + 1;
                @(posedge clk);
            end
            @(negedge clk); s_tvalid = 0; s_tlast = 0;
        end
    endtask

    integer i, g, r0;
    initial begin
        repeat (8) @(negedge clk); rst = 0; repeat (4) @(negedge clk);

        expect_frame(v.E_ARPREPLY); want = 1; host(v.H_ARPREQ, 0); wait_frames;

        for (i = 0; i < 5; i = i + 1) begin
            expect_frame(v.E_PING0 + 2*i); want = 2; host(v.H_PING0 + 2*i, 0); wait_frames;
        end

        rx_check = 1; want = 0;
        for (i = 0; i < 8; i = i + 1) begin
            rx_exp = v.P_UDP0 + 2*i; rx_sport = 5000 + i; host(v.H_UDP0 + 2*i, 0);
        end
        if (got != 8 || got_bad != 0) fail("datagram count");
        rx_exp = v.P_UDP5; rx_sport = 5005; want = 3; host(v.H_UDP5, 1);
        if (got != 9 || got_bad != 1) fail("MAC error not passed to tuser");
        rx_check = 0;
        want = 6; host(v.H_BADSUM, 0); want = 4; host(v.H_WRONGIP, 0); host(v.H_WRONGMAC, 0); want = 7; host(v.H_FRAG, 0);
        want = 5; host(v.H_ETYPE, 0); want = 8; host(v.H_PROTO, 0);
        want = 3; host(v.H_PING0, 1);             // bad frame: no reply
        repeat (200) @(negedge clk);

        expect_frame(v.E_ARPQ_H);
        fork
            app(v.P_TX0, HIP, 7000, 8000);
            begin wait_frames; expect_frame(v.E_TX0); want = 1; host(v.H_ARPREP_H, 0); end
        join
        for (i = 1; i < 5; i = i + 1) begin
            expect_frame(v.E_TX0 + 2*i); app(v.P_TX0 + 2*i, HIP, 7000 + i, 8000 + i);
        end
        wait_frames;
        expect_frame(v.E_TXB); app(v.P_TXB, 32'hFFFFFFFF, 9, 10); wait_frames;

        // unknown host: ARP first, then the datagram
        expect_frame(v.E_ARPQ_X);
        fork
            app(v.P_TXX, XIP, 11, 12);
            begin wait_frames; expect_frame(v.E_TXX); want = 1; host(v.H_ARPREP_X, 0); end
        join
        wait_frames;

        // nobody answers: three requests, then the datagram is dropped
        g = drops;
        expect_frame(v.E_ARPQ_DEAD); expect_frame(v.E_ARPQ_DEAD); expect_frame(v.E_ARPQ_DEAD);
        app(v.P_TXX, DEAD, 11, 12);
        repeat (50) @(negedge clk);
        if (exp_rd != exp_wr || drops != g + 1) fail("ARP retry / drop");

        expect_frame(v.E_ARPQ_H);
        fork
            app(v.P_AFTER, HIP, 13, 14);
            begin wait_frames; expect_frame(v.E_AFTER); want = 1; host(v.H_ARPREP_H, 0); end
        join
        wait_frames;

        // ---- ARP guard (the cache now holds the host)
        r0 = rejected;
        want = 1; host(v.H_SPOOF_REP, 0);                     // forged reply for a cached host
        if (rejected != r0 + 1) fail("forged reply not rejected");
        expect_frame(v.E_REPLY_SPOOF); want = 1; host(v.H_SPOOF_REQ, 0); wait_frames;
        if (rejected != r0 + 2) fail("conflicting request not rejected");
        expect_frame(v.E_ARPQ_H);                             // entry dropped, so ask again
        fork
            app(v.P_AFTER, HIP, 13, 14);
            begin wait_frames; expect_frame(v.E_AFTER2); want = 1; host(v.H_ARPREP_H, 0); end
        join
        wait_frames;
        want = 8; host(v.H_CONFLICT, 0); repeat (50) @(negedge clk);
        if (conflicts != 1) fail("address conflict not reported");

        fuzzing = 1; exp_rd = exp_wr; rx_check = 0; fuzz_on = 1; fuzz(600); repeat (8000) @(negedge clk);
        if (verdicts != sent_frames) begin fail("verdict count"); $display("  %0d frames %0d verdicts", sent_frames, verdicts); end
        if (outputs > deliver_ok) fail("payload delivered without a matching verdict");
        if (errors == 0) $display("TEST PASSED (udp_ip: ARP, ping, %0d datagrams in, %0d frames out = Python reference)", got, exp_rd);
        else $display("TEST FAILED (%0d errors)", errors);
        $finish;
    end
    initial begin #2000000; $display("TIMEOUT (sent %0d of %0d)", exp_rd, exp_wr); $finish; end
endmodule
