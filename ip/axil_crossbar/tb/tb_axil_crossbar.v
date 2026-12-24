`timescale 1ns/1ps
// Random multi-master traffic through the crossbar:
//  - every slave is an AXI4-Lite memory model with random ready / response delays and
//    protocol-stability checkers; it also checks that it only sees addresses of its own window
//  - every master owns a private word window in each slave, keeps a model of it and checks
//    all read data; it also hits unmapped addresses and expects DECERR (2'b11) on write and read
//  - masters run concurrently, so arbitration, per-slave locking and parallelism are exercised
module axl_slv #(parameter SID = 0, parameter AW = 32, parameter DW = 32) (
    input  wire clk, input wire rstn,
    input  wire [AW-1:0] awaddr, input wire awvalid, output reg awready,
    input  wire [DW-1:0] wdata, input wire [DW/8-1:0] wstrb, input wire wvalid, output reg wready,
    output reg [1:0] bresp, output reg bvalid, input wire bready,
    input  wire [AW-1:0] araddr, input wire arvalid, output reg arready,
    output reg [DW-1:0] rdata, output reg [1:0] rresp, output reg rvalid, input wire rready,
    output reg [31:0] errs, output reg [31:0] nwr, output reg [31:0] nrd
);
    reg [DW-1:0] mem [0:255];
    reg [AW-1:0] a_aw; reg have_aw, have_w; reg [DW-1:0] d_w; reg [DW/8-1:0] s_w;
    integer i, bw;
    // stability checkers
    reg pawv = 0, paw_rdy = 0, pwv = 0, pw_rdy = 0, parv = 0, par_rdy = 0;
    reg [AW-1:0] paw_a, par_a; reg [DW-1:0] pw_d;
    initial begin errs = 0; nwr = 0; nrd = 0; for (i = 0; i < 256; i = i + 1) mem[i] = 0; end

    always @(posedge clk) begin
        if (!rstn) begin
            awready <= 0; wready <= 0; bvalid <= 0; arready <= 0; rvalid <= 0; have_aw <= 0; have_w <= 0;
            pawv = 0; pwv = 0; parv = 0;
        end else begin
            // checkers (previous cycle: valid && !ready  -> must still be valid with stable payload)
            if (pawv && !paw_rdy && (!awvalid || awaddr !== paw_a)) begin errs = errs + 1; $display("S%0d: AW changed before accept", SID); end
            if (pwv && !pw_rdy && (!wvalid || wdata !== pw_d)) begin errs = errs + 1; $display("S%0d: W changed before accept", SID); end
            if (parv && !par_rdy && (!arvalid || araddr !== par_a)) begin errs = errs + 1; $display("S%0d: AR changed before accept", SID); end
            pawv = awvalid; paw_rdy = awready; paw_a = awaddr;
            pwv = wvalid;   pw_rdy = wready;   pw_d = wdata;
            parv = arvalid; par_rdy = arready; par_a = araddr;

            // ---- write ----
            awready <= (!have_aw && !bvalid) && (($random & 3) != 0);
            wready  <= (!have_w  && !bvalid) && (($random & 3) != 0);
            if (awvalid && awready) begin
                have_aw <= 1; a_aw <= awaddr;
                if (awaddr[AW-1:12] !== SID) begin errs = errs + 1; $display("S%0d: AW addr %h outside window", SID, awaddr); end
            end
            if (wvalid && wready) begin have_w <= 1; d_w <= wdata; s_w <= wstrb; end
            if (have_aw && have_w && !bvalid && (($random & 3) == 0)) begin
                for (bw = 0; bw < DW/8; bw = bw + 1) if (s_w[bw]) mem[a_aw[9:2]][bw*8 +: 8] <= d_w[bw*8 +: 8];
                bvalid <= 1; bresp <= 2'b00; have_aw <= 0; have_w <= 0; nwr = nwr + 1;
            end
            if (bvalid && bready) bvalid <= 0;

            // ---- read ----
            arready <= !rvalid && (($random & 3) != 0);
            if (arvalid && arready) begin
                if (araddr[AW-1:12] !== SID) begin errs = errs + 1; $display("S%0d: AR addr %h outside window", SID, araddr); end
                rdata <= mem[araddr[9:2]]; rresp <= 2'b00; nrd = nrd + 1;
                rvalid <= 1;
            end
            if (rvalid && rready) rvalid <= 0;
        end
    end
endmodule

module axl_mst #(parameter MID = 0, parameter NS = 2, parameter NOPS = 200, parameter AW = 32, parameter DW = 32) (
    input  wire clk, input wire rstn,
    output reg [AW-1:0] awaddr, output reg awvalid, input wire awready,
    output reg [DW-1:0] wdata, output reg [DW/8-1:0] wstrb, output reg wvalid, input wire wready,
    input  wire [1:0] bresp, input wire bvalid, output reg bready,
    output reg [AW-1:0] araddr, output reg arvalid, input wire arready,
    input  wire [DW-1:0] rdata, input wire [1:0] rresp, input wire rvalid, output reg rready,
    output reg done, output reg [31:0] errs
);
    reg [31:0] model [0:NS*64-1];
    integer n, i, t, w, k, nerrdec;
    reg [AW-1:0] a; reg [DW-1:0] d; reg [3:0] s;

    task wr(input [AW-1:0] ad, input [DW-1:0] dt, input [3:0] st, output [1:0] rsp);
        integer dly_a, dly_w;
        begin
            dly_a = $random & 3; dly_w = $random & 3;
            @(negedge clk);
            fork
                begin repeat (dly_a) @(negedge clk); awaddr = ad; awvalid = 1;
                      @(posedge clk); while (!awready) @(posedge clk); @(negedge clk); awvalid = 0; end
                begin repeat (dly_w) @(negedge clk); wdata = dt; wstrb = st; wvalid = 1;
                      @(posedge clk); while (!wready) @(posedge clk); @(negedge clk); wvalid = 0; end
            join
            bready = (($random & 1) == 0);
            @(posedge clk); while (!(bvalid && bready)) begin @(negedge clk); bready = (($random & 1) == 0); @(posedge clk); end
            rsp = bresp;
            @(negedge clk); bready = 0;
        end
    endtask

    task rd(input [AW-1:0] ad, output [DW-1:0] dt, output [1:0] rsp);
        begin
            @(negedge clk);
            repeat ($random & 3) @(negedge clk);
            araddr = ad; arvalid = 1;
            @(posedge clk); while (!arready) @(posedge clk);
            @(negedge clk); arvalid = 0;
            rready = (($random & 1) == 0);
            @(posedge clk); while (!(rvalid && rready)) begin @(negedge clk); rready = (($random & 1) == 0); @(posedge clk); end
            dt = rdata; rsp = rresp;
            @(negedge clk); rready = 0;
        end
    endtask

    reg [1:0] rsp; reg [DW-1:0] rv;
    initial begin
        done = 0; errs = 0; awvalid = 0; wvalid = 0; bready = 0; arvalid = 0; rready = 0;
        awaddr = 0; wdata = 0; wstrb = 0; araddr = 0;
        for (i = 0; i < NS*64; i = i + 1) model[i] = 0;
        wait (rstn); repeat (3) @(posedge clk);
        for (n = 0; n < NOPS; n = n + 1) begin
            t = {$random} % (NS + 1);                  // NS = unmapped
            w = {$random} % 64;
            if (t == NS) a = ((NS + 1 + ({$random} % 4)) << 12) + 4*w;     // beyond the last window
            else         a = (t << 12) + 4*(MID*64 + w);
            if (MID*64 + w > 255 && t != NS) begin a = (t << 12) + 4*w; end
            if ($random & 1) begin
                d = $random; s = $random;
                wr(a, d, s, rsp);
                if (t == NS) begin
                    if (rsp !== 2'b11) begin errs = errs + 1; $display("M%0d write unmapped %h resp %b", MID, a, rsp); end
                end else begin
                    if (rsp !== 2'b00) begin errs = errs + 1; $display("M%0d write %h resp %b", MID, a, rsp); end
                    for (k = 0; k < 4; k = k + 1) if (s[k]) model[t*64 + w][k*8 +: 8] = d[k*8 +: 8];
                end
            end else begin
                rd(a, rv, rsp);
                if (t == NS) begin
                    if (rsp !== 2'b11) begin errs = errs + 1; $display("M%0d read unmapped %h resp %b", MID, a, rsp); end
                end else begin
                    if (rsp !== 2'b00) begin errs = errs + 1; $display("M%0d read %h resp %b", MID, a, rsp); end
                    if (rv !== model[t*64 + w]) begin errs = errs + 1; if (errs < 6) $display("M%0d read %h got %h exp %h", MID, a, rv, model[t*64 + w]); end
                end
            end
        end
        done = 1;
    end
endmodule

module xbar_env #(parameter NM = 3, parameter NS = 3, parameter NOPS = 300) (
    input wire clk, input wire rstn, output wire done, output wire [31:0] errs
);
    localparam AW = 32, DW = 32;
    function [NS*AW-1:0] mk_base(input integer x);
        integer s; begin mk_base = 0; for (s = 0; s < NS; s = s + 1) mk_base[s*AW +: AW] = s << 12; end
    endfunction
    function [NS*AW-1:0] mk_mask(input integer x);
        integer s; begin mk_mask = 0; for (s = 0; s < NS; s = s + 1) mk_mask[s*AW +: AW] = 32'hFFFFF000; end
    endfunction

    wire [NM*AW-1:0] s_awaddr, s_araddr; wire [NM-1:0] s_awvalid, s_awready, s_wvalid, s_wready, s_bvalid, s_bready, s_arvalid, s_arready, s_rvalid, s_rready;
    wire [NM*DW-1:0] s_wdata, s_rdata; wire [NM*4-1:0] s_wstrb; wire [NM*2-1:0] s_bresp, s_rresp;
    wire [NS*AW-1:0] m_awaddr, m_araddr; wire [NS-1:0] m_awvalid, m_awready, m_wvalid, m_wready, m_bvalid, m_bready, m_arvalid, m_arready, m_rvalid, m_rready;
    wire [NS*DW-1:0] m_wdata, m_rdata; wire [NS*4-1:0] m_wstrb; wire [NS*2-1:0] m_bresp, m_rresp;
    wire [NM-1:0] mdone; wire [NM*32-1:0] merr; wire [NS*32-1:0] serr, snwr, snrd;

    axil_crossbar #(.NM(NM), .NS(NS), .AW(AW), .DW(DW), .SLAVE_BASE(mk_base(0)), .SLAVE_MASK(mk_mask(0))) dut (
        .aclk(clk), .aresetn(rstn),
        .s_awaddr(s_awaddr), .s_awprot({NM*3{1'b0}}), .s_awvalid(s_awvalid), .s_awready(s_awready),
        .s_wdata(s_wdata), .s_wstrb(s_wstrb), .s_wvalid(s_wvalid), .s_wready(s_wready),
        .s_bresp(s_bresp), .s_bvalid(s_bvalid), .s_bready(s_bready),
        .s_araddr(s_araddr), .s_arprot({NM*3{1'b0}}), .s_arvalid(s_arvalid), .s_arready(s_arready),
        .s_rdata(s_rdata), .s_rresp(s_rresp), .s_rvalid(s_rvalid), .s_rready(s_rready),
        .m_awaddr(m_awaddr), .m_awprot(), .m_awvalid(m_awvalid), .m_awready(m_awready),
        .m_wdata(m_wdata), .m_wstrb(m_wstrb), .m_wvalid(m_wvalid), .m_wready(m_wready),
        .m_bresp(m_bresp), .m_bvalid(m_bvalid), .m_bready(m_bready),
        .m_araddr(m_araddr), .m_arprot(), .m_arvalid(m_arvalid), .m_arready(m_arready),
        .m_rdata(m_rdata), .m_rresp(m_rresp), .m_rvalid(m_rvalid), .m_rready(m_rready));

    genvar i;
    generate
        for (i = 0; i < NM; i = i + 1) begin : g_m
            axl_mst #(.MID(i), .NS(NS), .NOPS(NOPS)) m (.clk(clk), .rstn(rstn),
                .awaddr(s_awaddr[i*AW +: AW]), .awvalid(s_awvalid[i]), .awready(s_awready[i]),
                .wdata(s_wdata[i*DW +: DW]), .wstrb(s_wstrb[i*4 +: 4]), .wvalid(s_wvalid[i]), .wready(s_wready[i]),
                .bresp(s_bresp[i*2 +: 2]), .bvalid(s_bvalid[i]), .bready(s_bready[i]),
                .araddr(s_araddr[i*AW +: AW]), .arvalid(s_arvalid[i]), .arready(s_arready[i]),
                .rdata(s_rdata[i*DW +: DW]), .rresp(s_rresp[i*2 +: 2]), .rvalid(s_rvalid[i]), .rready(s_rready[i]),
                .done(mdone[i]), .errs(merr[i*32 +: 32]));
        end
        for (i = 0; i < NS; i = i + 1) begin : g_s
            axl_slv #(.SID(i)) s (.clk(clk), .rstn(rstn),
                .awaddr(m_awaddr[i*AW +: AW]), .awvalid(m_awvalid[i]), .awready(m_awready[i]),
                .wdata(m_wdata[i*DW +: DW]), .wstrb(m_wstrb[i*4 +: 4]), .wvalid(m_wvalid[i]), .wready(m_wready[i]),
                .bresp(m_bresp[i*2 +: 2]), .bvalid(m_bvalid[i]), .bready(m_bready[i]),
                .araddr(m_araddr[i*AW +: AW]), .arvalid(m_arvalid[i]), .arready(m_arready[i]),
                .rdata(m_rdata[i*DW +: DW]), .rresp(m_rresp[i*2 +: 2]), .rvalid(m_rvalid[i]), .rready(m_rready[i]),
                .errs(serr[i*32 +: 32]), .nwr(snwr[i*32 +: 32]), .nrd(snrd[i*32 +: 32]));
        end
    endgenerate

    integer j; reg [31:0] tot;
    always @* begin tot = 0; for (j = 0; j < NM; j = j + 1) tot = tot + merr[j*32 +: 32]; for (j = 0; j < NS; j = j + 1) tot = tot + serr[j*32 +: 32]; end
    assign errs = tot;
    assign done = &mdone;
endmodule

module tb_axil_crossbar;
    reg clk = 0, rstn = 0;
    always #5 clk = ~clk;
    wire [3:0] d; wire [31:0] e0, e1, e2, e3;
    xbar_env #(.NM(3), .NS(3), .NOPS(400)) a (clk, rstn, d[0], e0);
    xbar_env #(.NM(1), .NS(1), .NOPS(150)) b (clk, rstn, d[1], e1);
    xbar_env #(.NM(4), .NS(2), .NOPS(300)) c (clk, rstn, d[2], e2);
    xbar_env #(.NM(2), .NS(4), .NOPS(300)) e (clk, rstn, d[3], e3);
    initial begin
        repeat (5) @(posedge clk); rstn = 1;
        wait (&d); repeat (20) @(posedge clk);
        if ((e0 | e1 | e2 | e3) == 0) $display("TEST PASSED (axil_crossbar 3x3, 1x1, 4x2, 2x4)");
        else $display("TEST FAILED (errs %0d %0d %0d %0d)", e0, e1, e2, e3);
        $finish;
    end
    initial begin #200000000; $display("TIMEOUT d=%b", d); $finish; end
endmodule
