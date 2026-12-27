`timescale 1ns/1ps
// GMII loopback and MII loopback. Every frame on the wire is compared byte for byte
// (preamble, data, padding, FCS) with vectors whose FCS comes from Python zlib.crc32.
// Also: inter-frame gap, corrupted bit, rx_er, runt, oversize, abort and underrun.
module tb_eth_mac;
    reg clk = 0, rst = 1, mii = 0;
    always #4 clk = ~clk;

    eth_ref_vectors ref_v();

    reg  [7:0] s_tdata = 0;
    reg        s_tvalid = 0, s_tlast = 0, s_tuser = 0;
    wire       s_tready;
    wire [7:0] m_tdata;
    wire       m_tvalid, m_tlast, m_tuser;
    wire [7:0] txd;
    wire       tx_en, tx_er, underrun;

    reg        flip = 0, force_er = 0, inj = 0, inj_dv = 0;
    reg  [7:0] inj_d = 0;
    wire [7:0] rxd   = inj ? inj_d : (txd ^ {7'd0, flip});
    wire       rx_dv = inj ? inj_dv : tx_en;
    wire       rx_er = inj ? 1'b0 : (tx_er | force_er);

    eth_mac dut (
        .clk(clk), .rst(rst), .rclk(clk), .rrst(rst), .cfg_mii(mii),
        .s_tdata(s_tdata), .s_tvalid(s_tvalid), .s_tready(s_tready), .s_tlast(s_tlast), .s_tuser(s_tuser),
        .m_tdata(m_tdata), .m_tvalid(m_tvalid), .m_tlast(m_tlast), .m_tuser(m_tuser),
        .gmii_txd(txd), .gmii_tx_en(tx_en), .gmii_tx_er(tx_er),
        .gmii_rxd(rxd), .gmii_rx_dv(rx_dv), .gmii_rx_er(rx_er), .tx_underrun(underrun));

    integer errors = 0, underruns = 0;
    task fail(input [255:0] msg);
        begin errors = errors + 1; if (errors < 20) $display("ERROR @%0t: %0s", $time, msg); end
    endtask

    // ------------------------------------------------ wire monitor
    reg        check_wire = 1;
    integer    wk = 0, wn = 0, gap = 1000, min_gap = 1000;
    reg        en_d = 0, half = 0;
    reg [3:0]  low;
    always @(posedge clk) begin
        if (tx_en) begin
            if (!en_d) begin
                wn = 0; half = 0;
                if (gap < min_gap) min_gap = gap;
                gap = 0;
            end
            if (mii && !half) begin low = txd[3:0]; half = 1; end
            else begin
                half = 0;
                if (check_wire) begin
                    if (wn < 7) begin if ((mii ? {txd[3:0], low} : txd) !== 8'h55) fail("preamble"); end
                    else if (wn == 7) begin if ((mii ? {txd[3:0], low} : txd) !== 8'hD5) fail("SFD"); end
                    else if ((mii ? {txd[3:0], low} : txd) !== ref_v.mem[ref_v.start[wk] + wn - 8]) fail("wire byte / FCS");
                end
                wn = wn + 1;
            end
        end else begin
            if (en_d) begin
                if (check_wire) begin
                    if (wn != ref_v.n_wire[wk] + 8) fail("wire frame length");
                    wk = wk + 1;
                end
            end
            gap = gap + 1;
        end
        en_d = tx_en;
        if (underrun) underruns = underruns + 1;
    end

    // ------------------------------------------------ stream monitor
    integer rk = 0, rn = 0, frames = 0, bad_frames = 0;
    reg     check_rx = 1;
    reg     last_user = 0;
    always @(posedge clk) if (m_tvalid) begin
        if (check_rx && m_tdata !== ref_v.mem[ref_v.start[rk] + rn]) fail("rx data");
        rn = rn + 1;
        if (m_tlast) begin
            if (check_rx) begin
                if (rn != ref_v.n_wire[rk] - 4) fail("rx length");
                if (m_tuser) fail("good frame flagged bad");
                rk = rk + 1;
            end
            frames = frames + 1; if (m_tuser) bad_frames = bad_frames + 1;
            last_user = m_tuser; rn = 0;
        end
    end

    // ------------------------------------------------ driver
    task send(input integer k, input integer stall_at, input integer abort_at);
        integer i;
        begin
            i = 0;
            while (i < ref_v.n_in[k]) begin
                @(negedge clk);
                if (i == stall_at) begin s_tvalid = 0; stall_at = -1; repeat (3) @(negedge clk); end
                s_tvalid = 1; s_tdata = ref_v.mem[ref_v.start[k] + i];
                s_tlast = (i == ref_v.n_in[k] - 1); s_tuser = (i == abort_at);
                #1; if (s_tready) i = i + 1;
            end
        end
    endtask
    task idle(input integer n);
        begin @(negedge clk); s_tvalid = 0; s_tlast = 0; s_tuser = 0; repeat (n) @(negedge clk); end
    endtask

    task expect_bad(input integer f_old, input [255:0] what);
        begin if (frames != f_old + 1 || !last_user) fail(what); end
    endtask

    task raw_frame(input integer nbytes);       // preamble + nbytes of zeros
        integer i;
        begin
            inj = 1;
            for (i = 0; i < 8 + nbytes; i = i + 1) begin
                @(negedge clk); inj_dv = 1; inj_d = (i < 7) ? 8'h55 : (i == 7) ? 8'hD5 : 8'h00;
            end
            @(negedge clk); inj_dv = 0;
            repeat (20) @(negedge clk); inj = 0;
        end
    endtask

    integer m, k, f0;
    initial begin
        repeat (8) @(negedge clk); rst = 0;
        for (m = 0; m < 2; m = m + 1) begin
            mii = m; repeat (10) @(negedge clk);
            wk = 0; rk = 0; check_wire = 1; check_rx = 1; min_gap = 1000; gap = 1000;
            for (k = 0; k < ref_v.NFRAMES; k = k + 1) send(k, -1, -1);   // back to back
            idle(200);
            if (wk != ref_v.NFRAMES || rk != ref_v.NFRAMES) fail("frame count");
            if (min_gap != (m ? 24 : 12)) fail("inter-frame gap");
            check_wire = 0; check_rx = 0;

            f0 = frames; fork send(7, -1, -1); begin repeat (m ? 100 : 50) @(negedge clk); flip = 1; @(negedge clk); flip = 0; end join
            idle(100); expect_bad(f0, "corrupted bit not flagged");
            f0 = frames; fork send(7, -1, -1); begin repeat (m ? 100 : 50) @(negedge clk); force_er = 1; @(negedge clk); force_er = 0; end join
            idle(100); expect_bad(f0, "rx_er not flagged");
            f0 = frames; send(7, -1, 30); idle(100); expect_bad(f0, "aborted frame not flagged");
            f0 = frames; k = underruns; send(7, 40, -1); idle(200);
            expect_bad(f0, "underrun frame not flagged");
            if (underruns != k + 1) fail("underrun pulse");
            f0 = frames; send(8, -1, -1); idle(200);
            if (frames != f0 + 1 || last_user) fail("no recovery after errors");
        end
        mii = 0; repeat (10) @(negedge clk);
        f0 = frames; raw_frame(20);   expect_bad(f0, "runt not flagged");
        f0 = frames; raw_frame(1600); expect_bad(f0, "oversize not flagged");

        if (errors == 0) $display("TEST PASSED (eth_mac: %0d frames, GMII and MII, FCS = Python reference)", frames);
        else $display("TEST FAILED (%0d errors)", errors);
        $finish;
    end
    initial begin #3000000; $display("TIMEOUT"); $finish; end
endmodule
