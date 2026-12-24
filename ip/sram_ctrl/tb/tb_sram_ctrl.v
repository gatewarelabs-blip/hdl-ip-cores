`timescale 1ns/1ps
// Asynchronous SRAM behavioural model with datasheet-style timing checks:
//   read : data valid TAA after the last address / OE change (before that the bus is stale or X)
//   write: address setup TSA before WE# falls, WE# pulse >= TWP, data setup TSD before WE# rises,
//          address / data hold THD after WE# rises
module async_sram_model #(parameter AW = 10, parameter DW = 16,
    parameter real TAA = 15.0, parameter real TSA = 15.0, parameter real TWP = 25.0, parameter real TSD = 10.0, parameter real THD = 8.0) (
    input wire [AW-1:0] addr, input wire [DW-1:0] dq_o, input wire dq_oe,
    output wire [DW-1:0] dq_i, input wire ce_n, input wire oe_n, input wire we_n, input wire [DW/8-1:0] be_n,
    output reg [31:0] viol
);
    reg [DW-1:0] mem [0:(1<<AW)-1];
    integer i;
    initial begin viol = 0; for (i = 0; i < (1<<AW); i = i + 1) mem[i] = 0; end

    wire [DW-1:0] rd_pre = (!ce_n && !oe_n && !dq_oe) ? mem[addr] : {DW{1'bx}};
    assign #(TAA) dq_i = rd_pre;

    realtime t_addr = 0, t_dq = 0, t_wefall = 0, t_werise = -1000;
    always @(addr) begin
        if (($realtime - t_werise) < THD && t_werise > 0 && $realtime > 1) begin viol = viol + 1; $display("%m: address hold violation (%0t)", $realtime); end
        t_addr = $realtime;
    end
    always @(dq_o) begin
        if (($realtime - t_werise) < THD && t_werise > 0 && $realtime > 1 && dq_oe) begin viol = viol + 1; $display("%m: data hold violation"); end
        t_dq = $realtime;
    end
    always @(negedge we_n) if (!ce_n) begin
        t_wefall = $realtime;
        if (($realtime - t_addr) < TSA) begin viol = viol + 1; $display("%m: address setup violation: %0f ns", $realtime - t_addr); end
    end
    integer b;
    always @(posedge we_n) if (!ce_n && t_wefall > 0) begin
        if (($realtime - t_wefall) < TWP) begin viol = viol + 1; $display("%m: WE# pulse too short: %0f ns", $realtime - t_wefall); end
        if (($realtime - t_dq) < TSD) begin viol = viol + 1; $display("%m: data setup violation: %0f ns", $realtime - t_dq); end
        for (b = 0; b < DW/8; b = b + 1) if (!be_n[b]) mem[addr][b*8 +: 8] = dq_o[b*8 +: 8];
        t_werise = $realtime; t_wefall = 0;
    end
endmodule

module sram_env #(parameter AW = 10, parameter DW = 16, parameter TR = 2, parameter TA = 2, parameter TW = 3, parameter TH = 1,
    parameter real TAA = 15.0, parameter real TSA = 15.0, parameter real TWP = 25.0, parameter real TSD = 10.0, parameter real THD = 8.0,
    parameter NOPS = 3000) (
    input wire clk, output reg done, output reg [31:0] errs
);
    reg rst = 1;
    reg req_valid = 0, req_we = 0; reg [AW-1:0] req_addr = 0; reg [DW-1:0] req_wdata = 0; reg [DW/8-1:0] req_be = 0;
    wire req_ready, resp_valid; wire [DW-1:0] resp_rdata;
    wire [AW-1:0] sram_addr; wire [DW-1:0] sram_dq_o, sram_dq_i; wire sram_dq_oe, sram_ce_n, sram_oe_n, sram_we_n; wire [DW/8-1:0] sram_be_n;
    wire [31:0] viol;

    sram_ctrl #(.AW(AW), .DW(DW), .T_RD(TR), .T_AS(TA), .T_WP(TW), .T_WH(TH)) dut (.clk(clk), .rst(rst),
        .req_valid(req_valid), .req_ready(req_ready), .req_we(req_we), .req_addr(req_addr), .req_wdata(req_wdata), .req_be(req_be),
        .resp_valid(resp_valid), .resp_rdata(resp_rdata),
        .sram_addr(sram_addr), .sram_dq_o(sram_dq_o), .sram_dq_oe(sram_dq_oe), .sram_dq_i(sram_dq_i),
        .sram_ce_n(sram_ce_n), .sram_oe_n(sram_oe_n), .sram_we_n(sram_we_n), .sram_be_n(sram_be_n));
    async_sram_model #(.AW(AW), .DW(DW), .TAA(TAA), .TSA(TSA), .TWP(TWP), .TSD(TSD), .THD(THD)) ram (
        .addr(sram_addr), .dq_o(sram_dq_o), .dq_oe(sram_dq_oe), .dq_i(sram_dq_i), .ce_n(sram_ce_n), .oe_n(sram_oe_n),
        .we_n(sram_we_n), .be_n(sram_be_n), .viol(viol));

    reg [DW-1:0] shadow [0:(1<<AW)-1];
    integer n, i, k, wait_cyc, lat_ok;
    reg [DW-1:0] exp_d;
    integer rd_cycle, acc_cycle, cyc = 0;
    always @(posedge clk) cyc <= cyc + 1;
    integer lat_errs = 0, data_errs = 0;

    initial begin
        done = 0; errs = 0;
        for (i = 0; i < (1<<AW); i = i + 1) shadow[i] = 0;
        repeat (4) @(posedge clk); rst = 0; repeat (2) @(posedge clk);
        for (n = 0; n < NOPS; n = n + 1) begin
            @(negedge clk);
            repeat ({$random} % 3) @(negedge clk);
            while (!req_ready) @(negedge clk);
            req_addr = {$random} % (1 << AW);
            if (n < 64) req_addr = n;                          // touch the first words early
            req_we = ($random & 1);
            req_wdata = $random; req_be = $random;
            if (req_we) begin
                req_valid = 1; @(posedge clk); acc_cycle = cyc + 1; #1;
                for (k = 0; k < DW/8; k = k + 1) if (req_be[k]) shadow[req_addr][k*8 +: 8] = req_wdata[k*8 +: 8];
                @(negedge clk); req_valid = 0;
            end else begin
                req_valid = 1; exp_d = shadow[req_addr]; @(posedge clk); acc_cycle = cyc + 1; #1;
                @(negedge clk); req_valid = 0;
                wait_cyc = 0;
                while (!resp_valid && wait_cyc < 50) begin @(negedge clk); wait_cyc = wait_cyc + 1; end
                if (!resp_valid) begin errs = errs + 1; $display("no read response"); end
                else begin
                    // resp_valid is visible TR clock edges after the accepting edge
                    if (cyc - acc_cycle != TR) begin lat_errs = lat_errs + 1; if (lat_errs < 3) $display("read latency %0d expected %0d", cyc - acc_cycle, TR); end
                    if (resp_rdata !== exp_d) begin data_errs = data_errs + 1; if (data_errs < 4) $display("read %h got %h exp %h", req_addr, resp_rdata, exp_d); end
                end
            end
        end
        repeat (10) @(negedge clk);
        errs = errs + data_errs + lat_errs + viol;
        done = 1;
    end
endmodule

module tb_sram_ctrl;
    reg clk = 0;
    always #5 clk = ~clk;
    wire [4:0] d; wire [31:0] e0, e1, e2, e3, e4;
    // matched configurations: no violations, no data errors
    sram_env #(.AW(10), .DW(16), .TR(2), .TA(2), .TW(3), .TH(1)) a (clk, d[0], e0);
    sram_env #(.AW(9),  .DW(8),  .TR(2), .TA(2), .TW(3), .TH(1)) b (clk, d[1], e1);
    sram_env #(.AW(10), .DW(32), .TR(1), .TA(1), .TW(1), .TH(1), .TAA(5.0), .TSA(5.0), .TWP(8.0), .TSD(5.0), .THD(4.0)) c (clk, d[2], e2);
    sram_env #(.AW(10), .DW(16), .TR(5), .TA(4), .TW(6), .TH(3), .TAA(45.0), .TSA(35.0), .TWP(55.0), .TSD(30.0), .THD(25.0)) e (clk, d[3], e3);
    // negative control: the controller is configured too fast for this SRAM -> the checks MUST complain
    sram_env #(.AW(10), .DW(16), .TR(1), .TA(1), .TW(1), .TH(1), .NOPS(500)) neg (clk, d[4], e4);

    initial begin
        wait (&d); repeat (5) @(posedge clk);
        if ((e0 | e1 | e2 | e3) == 0 && e4 != 0) $display("TEST PASSED (sram_ctrl: 4 timing configs clean; mis-configured control flagged %0d problems)", e4);
        else $display("TEST FAILED (errs %0d %0d %0d %0d, negative control %0d)", e0, e1, e2, e3, e4);
        $finish;
    end
    initial begin #500000000; $display("TIMEOUT d=%b", d); $finish; end
endmodule
