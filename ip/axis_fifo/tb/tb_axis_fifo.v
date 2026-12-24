`timescale 1ns/1ps
module axis_chk #(parameter AW = 3, parameter PV = 50, parameter PR = 50, parameter N = 5000) (
    input wire clk, input wire rst, output reg done, output reg [31:0] errs, output reg [31:0] cycles_o
);
    localparam DW = 16, UW = 3;
    reg  [DW-1:0] s_tdata = 0; reg s_tlast = 0; reg [UW-1:0] s_tuser = 0; reg s_tvalid = 0;
    wire s_tready;
    wire [DW-1:0] m_tdata; wire m_tlast; wire [UW-1:0] m_tuser; wire m_tvalid;
    reg  m_tready = 0;
    wire [AW:0] level;
    wire pfull;
    localparam [AW:0] LIM = (1 << AW) - ((AW > 2) ? 1 : 0);   // run-time depth limit exercised

    axis_fifo #(.DW(DW), .UW(UW), .AW(AW)) dut (
        .clk(clk), .rst(rst),
        .s_tdata(s_tdata), .s_tlast(s_tlast), .s_tuser(s_tuser), .s_tvalid(s_tvalid), .s_tready(s_tready),
        .m_tdata(m_tdata), .m_tlast(m_tlast), .m_tuser(m_tuser), .m_tvalid(m_tvalid), .m_tready(m_tready),
        .level(level), .cfg_limit(LIM), .cfg_pf(LIM - 1), .prog_full(pfull));

    integer sent = 0, got = 0, cyc = 0;
    function [DW+UW:0] pat(input integer i);
        pat = {i[2:0], (i % 7) == 6, i[DW-1:0] * 16'd2654 + 16'd77};
    endfunction

    // source: hold data stable while valid & !ready (AXIS rule)
    always @(negedge clk) if (!rst) begin
        if (!(s_tvalid && !s_tready)) begin   // previous word accepted or idle
            if (sent < N && (($random & 255) * 100 / 256) < PV) begin
                {s_tuser, s_tlast, s_tdata} = pat(sent); s_tvalid = 1;
            end else s_tvalid = 0;
        end
        m_tready = ((($random & 255) * 100 / 256) < PR);
    end
    always @(posedge clk) if (!rst) begin
        cyc = cyc + 1;
        if (s_tvalid && s_tready) sent = sent + 1;
        if (m_tvalid && m_tready) begin
            if ({m_tuser, m_tlast, m_tdata} !== pat(got)) begin
                errs = errs + 1;
                if (errs < 5) $display("[AW=%0d] idx %0d got %h exp %h", AW, got, {m_tuser, m_tlast, m_tdata}, pat(got));
            end
            got = got + 1;
        end
    end
    always @(posedge clk) if (!rst && (pfull !== (level >= LIM - 1))) begin errs = errs + 1; $display("prog_full wrong"); end
    // stability check: m_* must not change while valid & !ready
    reg [DW+UW:0] last_m; reg last_stall = 0;
    always @(posedge clk) if (!rst) begin
        if (last_stall && ({m_tuser, m_tlast, m_tdata} !== last_m || !m_tvalid)) begin
            errs = errs + 1; $display("[AW=%0d] output changed during stall", AW);
        end
        last_stall = m_tvalid && !m_tready;
        last_m = {m_tuser, m_tlast, m_tdata};
    end

    initial begin
        done = 0; errs = 0; cycles_o = 0;
        wait (!rst);
        wait (got == N);
        cycles_o = cyc; done = 1;
    end
endmodule

module tb_axis_fifo;
    reg clk = 0, rst = 1;
    always #5 clk = ~clk;
    wire [3:0] d; wire [31:0] e0, e1, e2, e3, c0, c1, c2, c3;
    axis_chk #(.AW(3), .PV(50), .PR(50))  k0 (clk, rst, d[0], e0, c0);   // random both
    axis_chk #(.AW(3), .PV(100), .PR(30)) k1 (clk, rst, d[1], e1, c1);   // fills up
    axis_chk #(.AW(2), .PV(30), .PR(100)) k2 (clk, rst, d[2], e2, c2);   // stays empty
    axis_chk #(.AW(4), .PV(100), .PR(100), .N(4000)) k3 (clk, rst, d[3], e3, c3);   // full speed

    initial begin
        repeat (4) @(posedge clk); rst = 0;
        wait (&d);
        $display("full-speed run: %0d words in %0d cycles", 4000, c3);
        if ((e0|e1|e2|e3) == 0 && c3 < 4000 + 20) $display("TEST PASSED (axis_fifo)");
        else $display("TEST FAILED (errs %0d %0d %0d %0d, cycles %0d)", e0, e1, e2, e3, c3);
        $finish;
    end
    initial begin #50000000; $display("TIMEOUT"); $finish; end
endmodule
