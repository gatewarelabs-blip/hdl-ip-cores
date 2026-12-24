`timescale 1ns/1ps
// Behavioural SDRAM model with a protocol / timing checker. It is the reference for the controller:
//  - init sequence PREA, REF, REF, MRS (mode register must carry the expected CL, burst length 1)
//  - ACT only to a closed bank; RD/WR only to an open bank after tRCD
//  - PRE after tRAS and after write recovery (last write data + tWR) / read; ACT only tRP after PRE
//  - REF only with all banks idle (tRP after PRE); no command within tRFC after REF, tMRD after MRS
//  - write-to-read: a RD is not sampled before the previous write data has been stored
//  - tRRD between ACTs, refresh at least every T_REFI_MAX clocks, no bus contention on read data
//  - read data appears CL clocks after the edge that samples RD; write data is sampled CWL clocks after WR
module sdram_model #(
    parameter ROW_W = 4, parameter BANK_W = 2, parameter COL_W = 4, parameter DW = 32,
    parameter T_RCD = 3, parameter T_RP = 3, parameter T_RAS = 7, parameter T_RFC = 10, parameter T_WR = 3,
    parameter T_RRD = 2, parameter T_MRD = 2, parameter CL = 3, parameter CWL = 0, parameter T_REFI_MAX = 400
) (
    input wire clk,
    input wire cs_n, ras_n, cas_n, we_n,
    input wire [BANK_W-1:0] ba, input wire [10:0] a,
    input wire [DW-1:0] dq_o, input wire dq_oe, input wire [DW/8-1:0] dm,
    output wire [DW-1:0] dq_i,
    output reg [31:0] viol, output reg [31:0] n_ref, output reg [31:0] n_act, output reg [31:0] n_rd, output reg [31:0] n_wr, output reg [31:0] n_pre
);
    localparam NB = 1 << BANK_W;
    reg [DW-1:0] mem [0:(1<<(ROW_W+BANK_W+COL_W))-1];
    reg          m_open [0:NB-1];
    reg [ROW_W-1:0] m_row [0:NB-1];
    integer m_tact [0:NB-1], m_tpre [0:NB-1], m_preok [0:NB-1];
    integer mtime = 0, last_act = -1000, busy_until = 0, last_ref = 0, last_wdata = -1000;
    integer init_step = 0;                 // 0 expect PREA, 1 REF, 2 REF, 3 MRS, 4 done
    reg     init_done = 0, overdue = 0;
    integer i, b;
    reg [DW-1:0] rpipe [0:15]; reg rpv [0:15];
    reg [31:0] wp_due [0:7]; reg wp_v [0:7]; reg [ROW_W+BANK_W+COL_W-1:0] wp_a [0:7];
    integer j;

    initial begin
        viol = 0; n_ref = 0; n_act = 0; n_rd = 0; n_wr = 0; n_pre = 0;
        for (i = 0; i < (1<<(ROW_W+BANK_W+COL_W)); i = i + 1) mem[i] = 0;
        for (i = 0; i < NB; i = i + 1) begin m_open[i] = 0; m_row[i] = 0; m_tact[i] = -1000; m_tpre[i] = -1000; m_preok[i] = 0; end
        for (i = 0; i < 16; i = i + 1) begin rpv[i] = 0; rpipe[i] = 0; end
        for (i = 0; i < 8; i = i + 1) wp_v[i] = 0;
    end

    task bad(input [255:0] msg); begin viol = viol + 1; if (viol < 12) $display("%m @%0d: %0s", mtime, msg); end endtask

    wire [2:0] cmd = {ras_n, cas_n, we_n};
    reg all_closed;
    integer ph;
    wire [ROW_W+BANK_W+COL_W-1:0] cur_addr_dummy = 0;

    always @(posedge clk) begin
        // ---- pending write data (due now) ----
        for (j = 0; j < 8; j = j + 1)
            if (wp_v[j] && wp_due[j] == mtime) begin
                if (!dq_oe) bad("write data not driven");
                for (b = 0; b < DW/8; b = b + 1) if (!dm[b]) mem[wp_a[j]][b*8 +: 8] <= dq_o[b*8 +: 8];
                wp_v[j] = 0;
            end
        // ---- read data window: no bus contention ----
        if (rpv[CL-1] && dq_oe) bad("bus contention on read data");
        // ---- read pipeline shift ----
        for (j = 15; j > 0; j = j - 1) begin rpipe[j] <= rpipe[j-1]; rpv[j] <= rpv[j-1]; end
        rpv[0] <= 1'b0;

        if (!cs_n && cmd != 3'b111) begin
            if (mtime < busy_until) bad("command inside tRFC / tMRD window");
            if (!init_done && !(init_step == 0 && cmd == 3'b010 && a[10]) && !(init_step >= 1 && init_step <= 2 && cmd == 3'b001) && !(init_step == 3 && cmd == 3'b000))
                bad("illegal command during initialisation");
            case (cmd)
                3'b011: begin                                       // ACTIVE
                    n_act = n_act + 1;
                    if (m_open[ba]) bad("ACT to open bank");
                    if (mtime - m_tpre[ba] < T_RP) bad("tRP violated before ACT");
                    if (mtime - last_act < T_RRD) bad("tRRD violated");
                    m_open[ba] = 1; m_row[ba] = a[ROW_W-1:0]; m_tact[ba] = mtime; m_preok[ba] = mtime + T_RAS; last_act = mtime;
                end
                3'b101: begin                                       // READ
                    n_rd = n_rd + 1;
                    if (!m_open[ba]) bad("RD to closed bank");
                    else if (mtime - m_tact[ba] < T_RCD) bad("tRCD violated (RD)");
                    if (a[10]) bad("auto-precharge not expected");
                    if (mtime <= last_wdata) bad("RD before write data stored (write-to-read turnaround)");
                    rpipe[0] <= mem[{m_row[ba], ba, a[COL_W-1:0]}]; rpv[0] <= 1'b1;
                    if (mtime + 1 > m_preok[ba]) m_preok[ba] = mtime + 1;
                end
                3'b100: begin                                       // WRITE
                    n_wr = n_wr + 1;
                    if (!m_open[ba]) bad("WR to closed bank");
                    else if (mtime - m_tact[ba] < T_RCD) bad("tRCD violated (WR)");
                    if (a[10]) bad("auto-precharge not expected");
                    ph = -1;
                    for (j = 0; j < 8; j = j + 1) if (ph < 0 && !wp_v[j]) ph = j;
                    last_wdata = mtime + CWL;
                    wp_v[ph] = 1; wp_due[ph] = mtime + CWL; wp_a[ph] = {m_row[ba], ba, a[COL_W-1:0]};
                    if (CWL == 0) begin           // data is due at this very edge
                        if (!dq_oe) bad("write data not driven");
                        for (b = 0; b < DW/8; b = b + 1) if (!dm[b]) mem[wp_a[ph]][b*8 +: 8] <= dq_o[b*8 +: 8];
                        wp_v[ph] = 0;
                    end
                    if (mtime + CWL + 1 + T_WR > m_preok[ba]) m_preok[ba] = mtime + CWL + 1 + T_WR;
                end
                3'b010: begin                                       // PRECHARGE
                    n_pre = n_pre + 1;
                    for (i = 0; i < NB; i = i + 1)
                        if (a[10] || i == ba) begin
                            if (m_open[i]) begin
                                if (mtime < m_preok[i]) bad("PRE too early (tRAS / write recovery)");
                                m_open[i] = 0;
                            end
                            m_tpre[i] = mtime;
                        end
                    if (init_step == 0 && !init_done) init_step = 1;
                end
                3'b001: begin                                       // REFRESH
                    n_ref = n_ref + 1;
                    all_closed = 1;
                    for (i = 0; i < NB; i = i + 1) begin
                        if (m_open[i]) all_closed = 0;
                        if (mtime - m_tpre[i] < T_RP) bad("tRP violated before REF");
                    end
                    if (!all_closed) bad("REF with open bank");
                    busy_until = mtime + T_RFC; last_ref = mtime; overdue = 0;
                    if (!init_done) init_step = init_step + 1;
                end
                3'b000: begin                                       // MODE REGISTER SET
                    all_closed = 1;
                    for (i = 0; i < NB; i = i + 1) begin
                        if (m_open[i]) all_closed = 0;
                        if (mtime - m_tpre[i] < T_RP) bad("tRP violated before MRS");
                    end
                    if (!all_closed) bad("MRS with open bank");
                    if (a[6:4] != CL) bad("MRS: wrong CAS latency");
                    if (a[2:0] != 3'b000) bad("MRS: burst length must be 1");
                    busy_until = mtime + T_MRD;
                    init_done = 1; init_step = 4; last_ref = mtime;
                end
                default: bad("unknown command");
            endcase
        end
        if (init_done && !overdue && (mtime - last_ref > T_REFI_MAX)) begin overdue = 1; bad("refresh interval exceeded"); end
        mtime = mtime + 1;
    end

    assign dq_i = rpv[CL-1] ? rpipe[CL-1] : {DW{1'bx}};
endmodule

module dram_env #(
    parameter ROW_W = 4, parameter BANK_W = 2, parameter COL_W = 4, parameter DW = 32,
    parameter TRCD = 3, parameter TRP = 3, parameter TRAS = 7, parameter TRFC = 10, parameter TWR = 3,
    parameter TRRD = 2, parameter TMRD = 2, parameter CL = 3, parameter CWL = 0, parameter TREFI = 200, parameter TINIT = 50,
    parameter NEG = 0, parameter NOPS = 4000
) (
    input wire clk, output reg done, output reg [31:0] errs, output reg [31:0] viol_o
);
    localparam AWID = ROW_W + BANK_W + COL_W;
    function integer cl1(input integer x, input integer d); cl1 = (x - d < 1) ? 1 : x - d; endfunction

    reg rst = 1;
    reg req_valid = 0, req_we = 0; reg [AWID-1:0] req_addr = 0; reg [DW-1:0] req_wdata = 0; reg [DW/8-1:0] req_be = 0;
    wire req_ready, resp_valid, init_done; wire [DW-1:0] resp_rdata;
    wire cke, cs_n, ras_n, cas_n, we_n; wire [BANK_W-1:0] ba; wire [((ROW_W > 11) ? ROW_W : 11)-1:0] ca; wire [DW-1:0] dq_o, dq_i; wire dq_oe; wire [DW/8-1:0] dm;
    wire [31:0] viol, n_ref, n_act, n_rd, n_wr, n_pre;

    dram_ctrl #(.ROW_W(ROW_W), .BANK_W(BANK_W), .COL_W(COL_W), .DW(DW),
        .T_RCD(cl1(TRCD, NEG)), .T_RP(cl1(TRP, NEG)), .T_RAS(cl1(TRAS, NEG)), .T_RFC(TRFC), .T_WR(cl1(TWR, NEG)), .T_RRD(TRRD), .T_MRD(TMRD),
        .CL(CL), .CWL(CWL), .T_REFI(TREFI), .T_INIT(TINIT)) dut (
        .clk(clk), .rst(rst), .req_valid(req_valid), .req_ready(req_ready), .req_we(req_we), .req_addr(req_addr),
        .req_wdata(req_wdata), .req_be(req_be), .resp_valid(resp_valid), .resp_rdata(resp_rdata), .init_done(init_done),
        .cmd_cke(cke), .cmd_cs_n(cs_n), .cmd_ras_n(ras_n), .cmd_cas_n(cas_n), .cmd_we_n(we_n), .cmd_ba(ba), .cmd_a(ca),
        .dq_o(dq_o), .dq_oe(dq_oe), .dm(dm), .dq_i(dq_i));
    sdram_model #(.ROW_W(ROW_W), .BANK_W(BANK_W), .COL_W(COL_W), .DW(DW), .T_RCD(TRCD), .T_RP(TRP), .T_RAS(TRAS), .T_RFC(TRFC),
        .T_WR(TWR), .T_RRD(TRRD), .T_MRD(TMRD), .CL(CL), .CWL(CWL), .T_REFI_MAX(2*TREFI)) ram (
        .clk(clk), .cs_n(cs_n), .ras_n(ras_n), .cas_n(cas_n), .we_n(we_n), .ba(ba), .a(ca[10:0]),
        .dq_o(dq_o), .dq_oe(dq_oe), .dm(dm), .dq_i(dq_i), .viol(viol), .n_ref(n_ref), .n_act(n_act), .n_rd(n_rd), .n_wr(n_wr), .n_pre(n_pre));

    reg [DW-1:0] shadow [0:(1<<AWID)-1];
    reg          written [0:(1<<AWID)-1];
    integer n, i, k, tmo, data_errs = 0, last_row = 0, last_bank = 0;
    reg [DW-1:0] exp_d, merged;
    reg [AWID-1:0] ad;
    integer roll;
    reg [ROW_W-1:0] rr; reg [BANK_W-1:0] bb; reg [COL_W-1:0] cc;

    initial begin
        done = 0; errs = 0; viol_o = 0;
        for (i = 0; i < (1<<AWID); i = i + 1) begin shadow[i] = 0; written[i] = 0; end
        repeat (4) @(posedge clk); rst = 0;
        wait (init_done); repeat (3) @(posedge clk);
        for (n = 0; n < NOPS; n = n + 1) begin
            @(negedge clk);
            roll = {$random} % 100;
            if (roll < 8) repeat ({$random} % (TREFI/2 + 20)) @(negedge clk);        // idle stretches: refresh happens in idle
            else if (roll < 30) repeat ({$random} % 4) @(negedge clk);
            // address: row hit / bank conflict / random
            roll = {$random} % 100;
            rr = $random; bb = $random; cc = $random;
            if (roll < 45) begin rr = last_row; bb = last_bank; end
            else if (roll < 65) begin bb = last_bank; end
            ad = {rr, bb, cc};
            last_row = ad[COL_W+BANK_W +: ROW_W]; last_bank = ad[COL_W +: BANK_W];
            while (!req_ready) @(negedge clk);
            req_addr = ad; req_wdata = {$random, $random}; req_be = $random; req_we = ($random & 1) || !written[ad];
            req_valid = 1;
            @(posedge clk); #1; @(negedge clk); req_valid = 0;
            if (req_we) begin
                merged = shadow[ad];
                for (k = 0; k < DW/8; k = k + 1) if (req_be[k]) merged[k*8 +: 8] = req_wdata[k*8 +: 8];
                shadow[ad] = merged; written[ad] = 1;
            end else begin
                exp_d = shadow[ad]; tmo = 0;
                while (!resp_valid && tmo < 100) begin @(negedge clk); tmo = tmo + 1; end
                if (!resp_valid) begin errs = errs + 1; $display("no read response"); end
                else if (resp_rdata !== exp_d) begin data_errs = data_errs + 1; if (data_errs < 4) $display("read %h got %h exp %h", ad, resp_rdata, exp_d); end
            end
        end
        repeat (60) @(negedge clk);
        // coverage sanity: all command types were exercised, refreshes happened
        if (NEG == 0 && (n_act == 0 || n_pre == 0 || n_rd == 0 || n_wr == 0 || n_ref < 4)) begin errs = errs + 1; $display("coverage: act %0d pre %0d rd %0d wr %0d ref %0d", n_act, n_pre, n_rd, n_wr, n_ref); end
        errs = errs + data_errs;
        viol_o = viol;
        done = 1;
    end
endmodule

module tb_dram_ctrl;
    reg clk = 0;
    always #5 clk = ~clk;
    wire [3:0] d; wire [31:0] e0, e1, e2, en, v0, v1, v2, vn;
    // SDR-like: CL=3, CWL=0, 32-bit
    dram_env #(.DW(32), .CL(3), .CWL(0)) a (clk, d[0], e0, v0);
    // DDR-like command timing: CL=2, CWL=2, tighter schedule parameters, 16-bit, larger geometry
    dram_env #(.ROW_W(5), .COL_W(3), .DW(16), .TRCD(4), .TRP(4), .TRAS(9), .TRFC(14), .TWR(4), .TRRD(3), .TMRD(3), .CL(2), .CWL(2), .TREFI(150)) b (clk, d[1], e1, v1);
    // minimum timings, CL=1, 8-bit
    dram_env #(.DW(8), .TRCD(1), .TRP(1), .TRAS(1), .TRFC(2), .TWR(1), .TRRD(1), .TMRD(1), .CL(1), .CWL(0), .TREFI(100), .TINIT(20)) c (clk, d[2], e2, v2);
    // negative control: the controller is programmed with timings that are too short for the model -> must be flagged
    dram_env #(.DW(32), .NEG(2), .NOPS(800)) neg (clk, d[3], en, vn);

    initial begin
        wait (&d); repeat (5) @(posedge clk);
        if ((e0 | e1 | e2) == 0 && (v0 | v1 | v2) == 0 && vn != 0)
            $display("TEST PASSED (dram_ctrl: 3 configs clean, no timing violations; too-fast control flagged %0d violations)", vn);
        else $display("TEST FAILED (errs %0d %0d %0d, viol %0d %0d %0d, negative control viol %0d)", e0, e1, e2, v0, v1, v2, vn);
        $finish;
    end
    initial begin #1000000000; $display("TIMEOUT d=%b", d); $finish; end
endmodule
