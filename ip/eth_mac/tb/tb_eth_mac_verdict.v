`timescale 1ns/1ps
// Randomised receive test: 6 kinds of carrier burst with random preamble length and
// gap, GMII and MII. Every burst must produce exactly one verdict record with the
// expected code, length, preamble count and gap. Frames and FCS come from Python.
module tb_eth_mac_verdict;
    reg clk = 0, rst = 1, mii = 0;
    always #4 clk = ~clk;
    eth_ref_vectors v();

    reg        dv = 0, er = 0;
    reg  [7:0] d = 0;
    wire       st_valid, m_tvalid, m_tlast, m_tuser;
    wire [3:0] st_code;
    wire [15:0] st_len, st_gap;
    wire [7:0] st_pre;

    eth_mac #(.MAX_FRAME(600)) dut (
        .clk(clk), .rst(rst), .rclk(clk), .rrst(rst), .cfg_mii(mii),
        .s_tdata(8'd0), .s_tvalid(1'b0), .s_tready(), .s_tlast(1'b0), .s_tuser(1'b0),
        .m_tdata(), .m_tvalid(m_tvalid), .m_tlast(m_tlast), .m_tuser(m_tuser),
        .gmii_txd(), .gmii_tx_en(), .gmii_tx_er(), .gmii_rxd(d), .gmii_rx_dv(dv), .gmii_rx_er(er),
        .tx_underrun(), .rx_st_valid(st_valid), .rx_st_code(st_code), .rx_st_len(st_len),
        .rx_st_preamble(st_pre), .rx_st_gap(st_gap));

    integer errors = 0, sent = 0, seen = 0, seed = 21;
    integer x_code [0:1023], x_len [0:1023], x_pre [0:1023], x_gap [0:1023];
    integer hist [0:15];
    always @(posedge clk) if (st_valid) begin
        if (seen >= sent) errors = errors + 1;
        else begin
            if (st_code !== x_code[seen] || st_len !== x_len[seen] || st_pre !== x_pre[seen] ||
                (x_gap[seen] >= 0 && st_gap !== x_gap[seen])) begin
                errors = errors + 1;
                if (errors < 8) $display("ERROR burst %0d: code %0d/%0d len %0d/%0d pre %0d/%0d gap %0d/%0d",
                    seen, st_code, x_code[seen], st_len, x_len[seen], st_pre, x_pre[seen], st_gap, x_gap[seen]);
            end
            hist[st_code] = hist[st_code] + 1;
        end
        seen = seen + 1;
    end

    task byte_out(input [7:0] b, input e);
        begin
            @(negedge clk); dv = 1; er = e;
            if (mii) begin d = {4'd0, b[3:0]}; @(negedge clk); d = {4'd0, b[7:4]}; end
            else d = b;
        end
    endtask

    integer n, kind, k, code, len, pre, gap, i, bad_at, m;
    initial begin
        for (i = 0; i < 16; i = i + 1) hist[i] = 0;
        repeat (8) @(negedge clk); rst = 0;
        for (m = 0; m < 2; m = m + 1) begin
            mii = m; repeat (20) @(negedge clk);
            gap = -1;
            for (n = 0; n < 300; n = n + 1) begin
                kind = {$random(seed)} % 6;
                pre  = 1 + ({$random(seed)} % 7);
                k = {$random(seed)} % 11;                   // wire frames of 64 .. 516 bytes
                code = 0;
                case (kind)
                    1: code = 4;                        // one bit flipped
                    2: code = 3;                        // rx_er on one byte
                    3: code = 2;                        // cut short
                    4: begin k = 11 + ({$random(seed)} % 2); code = 5; end
                    5: code = 1;                        // preamble only
                    default: ;
                endcase
                len = (kind == 3) ? ({$random(seed)} % 64) : (kind == 5) ? 0 : v.n_wire[k];
                bad_at = (len > 0) ? ({$random(seed)} % len) : 0;
                x_code[sent] = code; x_len[sent] = len; x_pre[sent] = pre; x_gap[sent] = gap; sent = sent + 1;
                for (i = 0; i < pre; i = i + 1) byte_out(8'h55, 0);
                if (kind != 5) byte_out(8'hD5, 0);
                for (i = 0; i < len; i = i + 1)
                    byte_out(v.mem[v.start[k] + i] ^ ((kind == 1 && i == bad_at) ? 8'h04 : 8'h00), kind == 2 && i == bad_at);
                gap = 5 + ({$random(seed)} % 36);
                for (i = 0; i < gap; i = i + 1) begin
                    @(negedge clk); dv = 0; er = 0; if (mii) @(negedge clk);
                end
            end
            repeat (100) @(negedge clk);
        end
        for (i = 0; i <= 5; i = i + 1) if (hist[i] == 0) errors = errors + 1;   // every code seen
        if (errors == 0 && seen == sent)
            $display("TEST PASSED (eth_mac verdicts: %0d random bursts, %0d records, GMII and MII)", sent, seen);
        else $display("TEST FAILED (%0d errors, %0d bursts, %0d records)", errors, sent, seen);
        $finish;
    end
    initial begin #20000000; $display("TIMEOUT"); $finish; end
endmodule
