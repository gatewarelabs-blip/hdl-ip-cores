`timescale 1ns/1ps
// Root-complex model against the endpoint target.
// The model builds request TLPs from the header layouts of the PCIe Base Specification, keeps a
// byte-accurate reference copy of the BAR, and checks every completion field (status, byte count,
// lower address, lengths, split boundaries, IDs, TC, attributes, tag bits and data).
// X64 = 1 runs the same tests through the 64-bit stream adapters.
module tb_pcie_endpoint #(parameter X64 = 0);
    localparam BAR_AW = 14, MPS = 128, MPS_DW = MPS / 4, MEMDW = 1 << (BAR_AW - 2);
    localparam [15:0] CID = 16'h0300;

    reg clk = 0, rstn = 0;
    always #2 clk = ~clk;                               // 250 MHz

    integer errors = 0, checks = 0;
    reg     quiet = 0;                                  // performance phase: no random stalls
    function integer rnd(input integer n); rnd = {$random} % n; endfunction

    // ---------------- DW streams seen by the model ----------------
    reg  [31:0] rc_tdata = 0; reg rc_tvalid = 0, rc_tlast = 0; wire rc_tready;
    wire [31:0] ep_tdata; wire ep_tvalid, ep_tlast; reg ep_tready = 0;

    wire [BAR_AW-1:0] awaddr, araddr; wire awvalid, wvalid, bready, arvalid, rready;
    reg  awready = 0, wready = 0, bvalid = 0, arready = 0, rvalid = 0;
    wire [31:0] wdata; wire [3:0] wstrb; reg [31:0] rdata = 0; reg [1:0] bresp = 0, rresp = 0;
    wire e_uns, e_mal, e_poi, e_ucp, e_axi;

    wire core_ready;                                    // core back in its receive state

    generate if (X64 == 0) begin : g32
        assign core_ready = rc_tready;
        pcie_endpoint #(.BAR_AW(BAR_AW), .MPS_BYTES(MPS)) dut (
            .clk(clk), .rstn(rstn), .cfg_completer_id(CID),
            .rx_tdata(rc_tdata), .rx_tvalid(rc_tvalid), .rx_tlast(rc_tlast), .rx_tready(rc_tready),
            .tx_tdata(ep_tdata), .tx_tvalid(ep_tvalid), .tx_tlast(ep_tlast), .tx_tready(ep_tready),
            .m_axil_awaddr(awaddr), .m_axil_awvalid(awvalid), .m_axil_awready(awready),
            .m_axil_wdata(wdata), .m_axil_wstrb(wstrb), .m_axil_wvalid(wvalid), .m_axil_wready(wready),
            .m_axil_bresp(bresp), .m_axil_bvalid(bvalid), .m_axil_bready(bready),
            .m_axil_araddr(araddr), .m_axil_arvalid(arvalid), .m_axil_arready(arready),
            .m_axil_rdata(rdata), .m_axil_rresp(rresp), .m_axil_rvalid(rvalid), .m_axil_rready(rready),
            .err_unsupported(e_uns), .err_malformed(e_mal), .err_poisoned(e_poi), .err_unexpected_cpl(e_ucp), .err_axi(e_axi));
    end else begin : g64
        wire [63:0] rxd, txd; wire [7:0] rxk, txk; wire rxv, rxl, rxr, txv, txl, txr;
        assign core_ready = dut.u_core.rx_tready && !rxv;
        // test-bench side width conversion uses the same (separately checked by data) adapters
        pcie_axis_32to64 up (.clk(clk), .rstn(rstn), .s_tdata(rc_tdata), .s_tvalid(rc_tvalid), .s_tlast(rc_tlast), .s_tready(rc_tready),
            .m_tdata(rxd), .m_tkeep(rxk), .m_tvalid(rxv), .m_tlast(rxl), .m_tready(rxr));
        pcie_endpoint_x64 #(.BAR_AW(BAR_AW), .MPS_BYTES(MPS)) dut (
            .clk(clk), .rstn(rstn), .cfg_completer_id(CID),
            .rx_tdata(rxd), .rx_tkeep(rxk), .rx_tvalid(rxv), .rx_tlast(rxl), .rx_tready(rxr),
            .tx_tdata(txd), .tx_tkeep(txk), .tx_tvalid(txv), .tx_tlast(txl), .tx_tready(txr),
            .m_axil_awaddr(awaddr), .m_axil_awvalid(awvalid), .m_axil_awready(awready),
            .m_axil_wdata(wdata), .m_axil_wstrb(wstrb), .m_axil_wvalid(wvalid), .m_axil_wready(wready),
            .m_axil_bresp(bresp), .m_axil_bvalid(bvalid), .m_axil_bready(bready),
            .m_axil_araddr(araddr), .m_axil_arvalid(arvalid), .m_axil_arready(arready),
            .m_axil_rdata(rdata), .m_axil_rresp(rresp), .m_axil_rvalid(rvalid), .m_axil_rready(rready),
            .err_unsupported(e_uns), .err_malformed(e_mal), .err_poisoned(e_poi), .err_unexpected_cpl(e_ucp), .err_axi(e_axi));
        pcie_axis_64to32 down (.clk(clk), .rstn(rstn), .s_tdata(txd), .s_tkeep(txk), .s_tvalid(txv), .s_tlast(txl), .s_tready(txr),
            .m_tdata(ep_tdata), .m_tvalid(ep_tvalid), .m_tlast(ep_tlast), .m_tready(ep_tready));
    end endgenerate

    // ---------------- AXI4-Lite memory, error window in the last 256 bytes ----------------
    reg [31:0] mem [0:MEMDW-1];
    reg [31:0] ref_mem [0:MEMDW-1];
    reg aw_got = 0, w_got = 0; reg [BAR_AW-1:0] aw_q; reg [31:0] w_q; reg [3:0] s_q;
    integer naxi_wr = 0, naxi_rd = 0, b;
    function bad(input [BAR_AW-1:0] a); bad = (a >= (1 << BAR_AW) - 256); endfunction

    always @(posedge clk) begin
        if (!rstn) begin awready <= 0; wready <= 0; bvalid <= 0; arready <= 0; rvalid <= 0; aw_got <= 0; w_got <= 0; end
        else begin
            awready <= !aw_got && !bvalid && (quiet || rnd(3) != 0) && !(awvalid && awready);
            wready  <= !w_got  && !bvalid && (quiet || rnd(3) != 0) && !(wvalid && wready);
            if (awvalid && awready) begin aw_got <= 1; aw_q <= awaddr; end
            if (wvalid && wready)   begin w_got <= 1; w_q <= wdata; s_q <= wstrb; end
            if (aw_got && w_got && !bvalid && (quiet || rnd(3) != 0)) begin
                if (!bad(aw_q)) for (b = 0; b < 4; b = b + 1) if (s_q[b]) mem[aw_q[BAR_AW-1:2]][b*8 +: 8] <= w_q[b*8 +: 8];
                bvalid <= 1; bresp <= bad(aw_q) ? 2'b10 : 2'b00; aw_got <= 0; w_got <= 0; naxi_wr = naxi_wr + 1;
            end
            if (bvalid && bready) bvalid <= 0;
            arready <= !rvalid && (quiet || rnd(3) != 0) && !(arvalid && arready);
            if (arvalid && arready) begin
                rvalid <= 1; rdata <= mem[araddr[BAR_AW-1:2]]; rresp <= bad(araddr) ? 2'b10 : 2'b00; naxi_rd = naxi_rd + 1;
            end
            if (rvalid && rready) rvalid <= 0;
        end
    end

    // ---------------- completion capture ----------------
    reg [31:0] cap [0:65535];
    integer cap_start [0:4095], cap_len [0:4095];
    integer ncap = 0, wp = 0, cur = 0;
    always @(posedge clk) begin
        ep_tready <= quiet || (rnd(4) != 0);
        if (rstn && ep_tvalid && ep_tready) begin
            cap[wp] = ep_tdata; wp = wp + 1; cur = cur + 1;
            if (ep_tlast) begin cap_start[ncap] = wp - cur; cap_len[ncap] = cur; ncap = ncap + 1; cur = 0; end
        end
    end
    // stream rule: data and last must not change while waiting for ready
    reg hold = 0; reg [31:0] hd; reg hl;
    always @(posedge clk) begin
        if (rstn && hold && (!ep_tvalid || ep_tdata !== hd || ep_tlast !== hl)) fail("tx changed while stalled");
        hold <= rstn && ep_tvalid && !ep_tready; hd <= ep_tdata; hl <= ep_tlast;
    end

    integer n_uns = 0, n_mal = 0, n_poi = 0, n_ucp = 0, n_axi = 0;
    always @(posedge clk) begin
        if (rstn) begin n_uns = n_uns + e_uns; n_mal = n_mal + e_mal; n_poi = n_poi + e_poi; n_ucp = n_ucp + e_ucp; n_axi = n_axi + e_axi; end
    end

    task fail(input [511:0] m);
        begin errors = errors + 1; if (errors <= 25) $display("error @%0t: %0s", $time, m); end
    endtask
    task check(input ok, input [511:0] m);
        begin checks = checks + 1; if (ok !== 1'b1) fail(m); end
    endtask

    // ---------------- request side of the model ----------------
    reg [31:0] pkt [0:1100];
    integer    last_beat_time;

    task send(input integer n);                          // drive pkt[0..n-1] as one TLP
        integer i;
        begin
            i = 0;
            while (i < n) begin
                @(negedge clk);
                if (!quiet && rnd(5) == 0) rc_tvalid = 0;
                else begin
                    rc_tvalid = 1; rc_tdata = pkt[i]; rc_tlast = (i == n - 1);
                    @(posedge clk);
                    while (!rc_tready) @(posedge clk);
                    i = i + 1; last_beat_time = $time;
                end
            end
            @(negedge clk); rc_tvalid = 0; rc_tlast = 0;
        end
    endtask

    // first header DW: Fmt, Type, T9, TC, T8, Attr[2], TD, EP, Attr[1:0], Length
    function [31:0] dw0(input [2:0] fmt, input [4:0] typ, input [2:0] tc, input [2:0] attr, input [9:0] tag, input td, input ep, input [10:0] len);
        dw0 = {fmt, typ, tag[9], tc, tag[8], attr[2], 2'b00, td, ep, attr[1:0], 2'b00, len[9:0]};
    endfunction

    // request attributes used by the next request
    reg [15:0] q_rid = 16'h0100; reg [9:0] q_tag = 0; reg [2:0] q_tc = 0, q_attr = 0;
    reg        q_4dw = 0, q_td = 0, q_ep = 0;

    // Build a request header at byte address a; returns the header length in DW
    function integer build(input [2:0] fmt_data, input [4:0] typ, input [31:0] a, input integer len, input [3:0] fbe, input [3:0] lbe);
        integer h;
        begin
            h = q_4dw ? 4 : 3;
            pkt[0] = dw0({1'b0, fmt_data[0], q_4dw}, typ, q_tc, q_attr, q_tag, q_td, q_ep, len[10:0]);
            pkt[1] = {q_rid, q_tag[7:0], lbe, fbe};
            if (q_4dw) begin pkt[2] = 32'h0000_0012; pkt[3] = {a[31:2], 2'b00}; end
            else pkt[2] = {a[31:2], 2'b00};
            build = h;
        end
    endfunction

    task new_attr;
        begin
            q_rid = $random; q_tag = $random; q_tc = $random; q_attr = $random; q_4dw = rnd(2);
            q_td = (rnd(8) == 0); q_ep = 0;
        end
    endtask

    task wait_done;                                       // endpoint idle again
        integer guard;
        begin
            guard = 0;
            repeat (4) @(posedge clk);
            while ((!core_ready || ep_tvalid || rc_tvalid) && guard < 200000) begin @(posedge clk); guard = guard + 1; end
            check(guard < 200000, "endpoint stuck");
            repeat (4) @(posedge clk);
        end
    endtask

    // memory write with random payload; updates the reference
    task mem_write(input integer a, input integer len, input [3:0] fbe, input [3:0] lbe);
        integer h, i, k; reg [31:0] d; reg [3:0] be;
        begin
            h = build(3'b001, 5'b00000, a, len, fbe, lbe);
            for (i = 0; i < len; i = i + 1) begin
                d = $random; pkt[h + i] = d;
                be = (i == 0) ? fbe : (i == len - 1) ? lbe : 4'hF;
                if (!q_ep) for (k = 0; k < 4; k = k + 1) if (be[k] && !bad(a + 4 * i)) ref_mem[a / 4 + i][k*8 +: 8] = d[k*8 +: 8];
            end
            if (q_td) pkt[h + len] = $random;
            send(h + len + q_td);
            wait_done;
        end
    endtask

    function integer lead0(input [3:0] be); lead0 = be[0] ? 0 : be[1] ? 1 : be[2] ? 2 : be[3] ? 3 : 0; endfunction
    function integer trail0(input [3:0] be); trail0 = be[3] ? 0 : be[2] ? 1 : be[1] ? 2 : be[0] ? 3 : 0; endfunction

    // memory read and full check of the completion sequence
    integer first_latency;
    task mem_read(input integer a, input integer len, input [3:0] fbe, input [3:0] lbe);
        integer h, first_pk, p, s, l, dwa, rem, bc, off, i, chunk;
        reg [31:0] c0, c1, c2, want;
        reg stop;
        begin
            h = build(3'b000, 5'b00000, a, len, fbe, lbe);
            if (q_td) pkt[h] = $random;
            first_pk = ncap;
            send(h + q_td);
            wait_done;
            off = lead0(fbe);
            if (len == 1) bc = (fbe == 0) ? 1 : 4 - lead0(fbe) - trail0(fbe);
            else          bc = 4 * len - lead0(fbe) - trail0(lbe);
            dwa = a / 4; rem = len; p = first_pk; stop = 0;
            while (rem > 0 && !stop) begin
                chunk = MPS_DW - (dwa % MPS_DW);          // completions end on MPS boundaries
                if (chunk > rem) chunk = rem;
                if (p >= ncap) begin fail("missing completion"); stop = 1; end
                else begin
                    s = cap_start[p]; l = cap_len[p];
                    c0 = cap[s]; c1 = cap[s+1]; c2 = cap[s+2];
                    want = dw0(3'b010, 5'b01010, q_tc, q_attr, q_tag, 1'b0, 1'b0, chunk[10:0]);
                    // does this chunk touch the failing window?
                    if (!(len == 1 && fbe == 0) && bad(4 * (dwa + chunk - 1))) begin
                        want = dw0(3'b000, 5'b01010, q_tc, q_attr, q_tag, 1'b0, 1'b0, 11'd0);
                        check(c0 === want, "CA completion DW0");
                        check(c1 === {CID, 3'b100, 1'b0, bc[11:0]}, "CA completion DW1");
                        check(l == 3, "CA completion length");
                        stop = 1;
                    end else begin
                        check(c0 === want, "completion DW0");
                        check(c1 === {CID, 3'b000, 1'b0, bc[11:0]}, "completion DW1 (byte count)");
                        check(l == 3 + chunk, "completion length");
                        if (!(len == 1 && fbe == 0))
                            for (i = 0; i < chunk && i + 3 < l; i = i + 1)
                                check(cap[s+3+i] === ref_mem[dwa + i], "read data");
                    end
                    check(c2 === {q_rid, q_tag[7:0], 1'b0, dwa[4:0], off[1:0]}, "completion DW2 (lower address)");
                    bc = bc - (4 * chunk - off); off = 0; dwa = dwa + chunk; rem = rem - chunk; p = p + 1;
                end
            end
            check(ncap == p, "unexpected extra completion");
        end
    endtask

    // a non-posted request that must be answered with Unsupported Request
    task expect_ur(input [2:0] fmt_data, input [4:0] typ, input integer len, input integer bytes, input lk);
        integer h, i, first_pk, s, n0;
        begin
            h = build(fmt_data, typ, 32'h40, len, 4'hF, (len > 1) ? 4'hF : 4'h0);
            for (i = 0; i < (fmt_data[0] ? len : 0); i = i + 1) pkt[h + i] = $random;
            first_pk = ncap; n0 = n_uns;
            send(h + (fmt_data[0] ? len : 0) + q_td);
            wait_done;
            check(ncap == first_pk + 1, "UR: exactly one completion");
            s = cap_start[first_pk];
            check(cap[s] === dw0(3'b000, {4'b0101, lk}, q_tc, q_attr, q_tag, 1'b0, 1'b0, 11'd0), "UR DW0");
            check(cap[s+1] === {CID, 3'b001, 1'b0, bytes[11:0]}, "UR DW1");
            check(cap[s+2] === {q_rid, q_tag[7:0], 1'b0, lk ? 7'h40 : 7'h00}, "UR DW2");
            check(cap_len[first_pk] == 3, "UR length");
            check(n_uns == n0 + 1, "UR flag");
        end
    endtask

    // a TLP that must be dropped: no completion, no AXI access, flag raised
    task expect_drop(input integer n, input integer kind, input [511:0] what);
        integer pk, wr, rd, m, u, p;
        begin
            pk = ncap; wr = naxi_wr; rd = naxi_rd; m = n_mal; u = n_ucp; p = n_poi;
            send(n);
            wait_done;
            check(ncap == pk && naxi_wr == wr && naxi_rd == rd, what);
            check(n_mal == m + (kind == 0) && n_ucp == u + (kind == 1) && n_poi == p + (kind == 2), what);
        end
    endtask

    integer i, k, h, a, len, t0, t1, pk0;
    reg [3:0] fbe, lbe;

    initial begin
        for (i = 0; i < MEMDW; i = i + 1) begin mem[i] = $random; ref_mem[i] = mem[i]; end
        repeat (8) @(posedge clk); rstn = 1; repeat (4) @(posedge clk);

        // ---- every first byte enable, 1 DW ----
        for (i = 0; i < 16; i = i + 1) begin
            new_attr; mem_write(32'h100 + 4 * i, 1, i, 4'h0);
            new_attr; mem_read(32'h100 + 4 * i, 1, i, 4'h0);
        end
        // ---- every first/last byte enable combination that starts and ends with a byte ----
        for (i = 1; i < 16; i = i + 1)
            for (k = 1; k < 16; k = k + 1) begin
                new_attr; mem_write(32'h400 + 4 * ((i + k) % 32), 2 + (k % 3), i, k);
                new_attr; mem_read(32'h400 + 4 * ((i + k) % 32), 2 + (k % 3), i, k);
            end
        // ---- every alignment against the split boundary ----
        for (i = 0; i < MPS_DW; i = i + 1) begin
            new_attr; mem_read(32'h800 + 4 * i, 2 * MPS_DW + 1, 4'hF, 4'hF);
        end
        // ---- largest reads and writes ----
        new_attr; mem_read(32'h1000, 1024, 4'hF, 4'hF);
        new_attr; mem_read(32'h2000, 1024, 4'hE, 4'h1);
        new_attr; mem_write(32'h1000, MPS_DW, 4'hF, 4'hF);
        new_attr; mem_read(32'h1000, MPS_DW, 4'hF, 4'hF);
        // ---- random traffic (away from the error window) ----
        for (i = 0; i < 600; i = i + 1) begin
            new_attr;
            len = 1 + (rnd(3) == 0 ? rnd(300) : rnd(12));
            a = 4 * rnd(MEMDW - 64 - len);
            if ((a % 4096) + 4 * len > 4096) a = a - (a % 4096) + 4096 - 4 * len;
            fbe = $random; lbe = $random;
            if (len == 1) lbe = 0; else begin if (fbe == 0) fbe = 4'h8; if (lbe == 0) lbe = 4'h1; end
            if (rnd(2) && len <= MPS_DW) begin q_ep = (rnd(20) == 0); mem_write(a, len, fbe, lbe); end
            else mem_read(a, len, fbe, lbe);
        end
        for (i = 0; i < MEMDW; i = i + 1) if (mem[i] !== ref_mem[i]) fail("memory differs from reference");

        // ---- AXI errors ----
        new_attr; k = n_axi; mem_write((1 << BAR_AW) - 64, 4, 4'hF, 4'hF); check(n_axi == k + 4, "write error flag");
        new_attr; mem_read((1 << BAR_AW) - 64, 4, 4'hF, 4'hF);                      // fails at once
        new_attr; mem_read((1 << BAR_AW) - 512, 128, 4'hF, 4'hF);                   // fails in a later completion
        new_attr; mem_read((1 << BAR_AW) - 260, 8, 4'hC, 4'hF);
        new_attr; mem_read(32'h200, 4, 4'hF, 4'hF);                                 // still works

        // ---- unsupported non-posted requests ----
        new_attr; q_td = 0; q_4dw = 0; expect_ur(3'b000, 5'b00010, 1, 4, 0);        // IORd
        new_attr; q_td = 0; q_4dw = 0; expect_ur(3'b001, 5'b00010, 1, 4, 0);        // IOWr
        new_attr; q_td = 0; q_4dw = 0; expect_ur(3'b000, 5'b00100, 1, 4, 0);        // CfgRd0
        new_attr; q_td = 0; q_4dw = 0; expect_ur(3'b001, 5'b00101, 1, 4, 0);        // CfgWr1
        new_attr; q_td = 0;            expect_ur(3'b001, 5'b01100, 2, 4, 0);        // FetchAdd
        new_attr; q_td = 0; q_4dw = 0; expect_ur(3'b000, 5'b00001, 2, 8, 1);        // MRdLk
        new_attr; mem_read(32'h200, 8, 4'hF, 4'hF);

        // ---- messages: posted, flagged, no completion ----
        k = n_uns; pk0 = ncap;
        pkt[0] = dw0(3'b001, 5'b10100, 0, 0, 0, 0, 0, 0); pkt[1] = 32'h0100_0019; pkt[2] = 0; pkt[3] = 0; send(4); wait_done;
        pkt[0] = dw0(3'b011, 5'b10000, 0, 0, 0, 0, 0, 1); pkt[1] = 32'h0100_0050; pkt[2] = 0; pkt[3] = 0; pkt[4] = 32'h1; send(5); wait_done;
        check(n_uns == k + 2 && ncap == pk0, "messages");

        // ---- malformed, poisoned and unexpected TLPs ----
        q_4dw = 0; q_td = 0; q_ep = 0; q_tag = 7;
        h = build(3'b001, 5'b00000, 32'h300, 4, 4'hF, 4'hF); for (i = 0; i < 4; i = i + 1) pkt[h+i] = $random;
        expect_drop(h + 3, 0, "write with missing data");
        expect_drop(h + 5, 0, "write with extra data");
        expect_drop(2, 0, "truncated header");
        expect_drop(1, 0, "single DW");
        h = build(3'b000, 5'b00000, 32'h300, 4, 4'hF, 4'hF); expect_drop(h + 1, 0, "read with data beats");
        h = build(3'b000, 5'b00000, 32'h300, 1, 4'hF, 4'hF); expect_drop(h, 0, "1 DW with last BE");
        h = build(3'b000, 5'b00000, 32'h300, 4, 4'h0, 4'hF); expect_drop(h, 0, "first BE zero");
        h = build(3'b000, 5'b00000, 32'h300, 4, 4'hF, 4'h0); expect_drop(h, 0, "last BE zero");
        h = build(3'b000, 5'b00000, 32'h0FF8, 4, 4'hF, 4'hF); expect_drop(h, 0, "read across 4KB");
        h = build(3'b001, 5'b00000, 32'h1FFC, 2, 4'hF, 4'hF); pkt[h] = 1; pkt[h+1] = 2; expect_drop(h + 2, 0, "write across 4KB");
        h = build(3'b001, 5'b00000, 32'h400, MPS_DW + 1, 4'hF, 4'hF); for (i = 0; i <= MPS_DW; i = i + 1) pkt[h+i] = 0;
        expect_drop(h + MPS_DW + 1, 0, "payload above MPS");
        h = build(3'b000, 5'b11111, 32'h300, 1, 4'hF, 4'h0); expect_drop(h, 0, "undefined type");
        h = build(3'b000, 5'b00000, 32'h300, 1, 4'hF, 4'h0); pkt[0][31] = 1'b1; expect_drop(h, 0, "TLP prefix");
        h = build(3'b001, 5'b00000, 32'h300, 1100, 4'hF, 4'hF); for (i = 0; i < 1090; i = i + 1) pkt[h+i] = 0;
        expect_drop(1090, 0, "very long TLP");
        q_ep = 1; h = build(3'b001, 5'b00000, 32'h300, 1, 4'hF, 4'h0); pkt[h] = $random; expect_drop(h + 1, 2, "poisoned write"); q_ep = 0;
        pkt[0] = dw0(3'b010, 5'b01010, 0, 0, 0, 0, 0, 1); pkt[1] = 32'h0000_0004; pkt[2] = 32'h0100_0100; pkt[3] = 32'h55; expect_drop(4, 1, "unexpected CplD");
        pkt[0] = dw0(3'b000, 5'b01010, 0, 0, 0, 0, 0, 0); expect_drop(3, 1, "unexpected Cpl");
        new_attr; mem_write(32'h300, 8, 4'hF, 4'hF); new_attr; mem_read(32'h300, 8, 4'hF, 4'hF);

        // ---- reset in the middle of a read ----
        h = build(3'b000, 5'b00000, 32'h0, 512, 4'hF, 4'hF); send(h);
        repeat (50) @(posedge clk); rstn = 0; repeat (5) @(posedge clk); cur = 0; rstn = 1; repeat (5) @(posedge clk);
        new_attr; mem_read(32'h80, 40, 4'hF, 4'hF);
        for (i = 0; i < MEMDW; i = i + 1) if (mem[i] !== ref_mem[i]) fail("memory differs from reference (end)");

        // ---- performance: no stalls, 1-cycle AXI4-Lite slave ----
        quiet = 1; q_4dw = 0; q_td = 0; repeat (10) @(posedge clk);
        h = build(3'b000, 5'b00000, 32'h0, 1, 4'hF, 4'h0);
        fork
            send(h);
            begin @(posedge ep_tvalid); t1 = $time; end
        join
        $display("PERF read_latency_clocks %0d", (t1 - last_beat_time) / 4);
        wait_done;
        h = build(3'b000, 5'b00000, 32'h0, 1024, 4'hF, 4'hF); pk0 = ncap;
        send(h); t0 = last_beat_time; wait (ncap == pk0 + 4096 / MPS); t1 = $time;
        $display("PERF read_4096B_clocks %0d", (t1 - t0) / 4);
        wait_done;
        h = build(3'b001, 5'b00000, 32'h0, MPS_DW, 4'hF, 4'hF); for (i = 0; i < MPS_DW; i = i + 1) pkt[h+i] = i;
        @(negedge clk); t0 = $time; send(h + MPS_DW); wait (core_ready); t1 = $time;
        $display("PERF write_%0dB_clocks %0d", MPS, (t1 - t0) / 4);
        wait_done;

        if (errors == 0) $display("TEST PASSED (%0d checks, %0d completions%0s)", checks, ncap, X64 ? ", 64-bit streams" : "");
        else $display("TEST FAILED (%0d errors)", errors);
        $finish;
    end

    initial begin #4000000; $display("TIMEOUT"); $finish; end
endmodule
