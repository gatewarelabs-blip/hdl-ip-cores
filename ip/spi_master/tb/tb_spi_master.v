`timescale 1ns/1ps
// Loopback (mosi->miso) with RUN-TIME configuration: all four modes, several dividers,
// word lengths and bit orders on the SAME RTL (DW = 32). Also checks idle sclk level,
// edge count per word, cs_n framing and chip-select keep (bursts).
module spi_chk #(
    parameter CPOL = 0, parameter CPHA = 0, parameter DIV = 2, parameter NB = 8, parameter LSB = 0, parameter BURST = 0
) (
    input  wire clk, input  wire rst, output reg done, output reg [31:0] errs
);
    localparam DW = 32;
    localparam N = 60;
    localparam [DW-1:0] MASK = {DW{1'b1}} >> (DW - NB);

    reg  [DW-1:0] s_data = 0;
    reg           s_valid = 0, s_keep = 0;
    wire          s_ready, m_valid, sclk, mosi, cs_n;
    wire [DW-1:0] m_data;

    spi_master #(.DW(DW)) dut (
        .clk(clk), .rst(rst),
        .cfg_div(DIV[15:0]), .cfg_cpol(CPOL[0]), .cfg_cpha(CPHA[0]), .cfg_bits(NB[5:0]), .cfg_lsb_first(LSB[0]),
        .s_valid(s_valid), .s_data(s_data), .s_cs_keep(s_keep), .s_ready(s_ready),
        .m_valid(m_valid), .m_data(m_data), .sclk(sclk), .mosi(mosi), .cs_n(cs_n), .miso(mosi));

    integer sent = 0, got = 0, edges = 0, cs_falls = 0;
    function [DW-1:0] pat; input integer i; pat = ((i * 73 + 29) ^ (i << 3) ^ (i * 32'h01010101)) & MASK; endfunction
    function keep_f; input integer i; keep_f = BURST ? ((i % 4) != 3) : 1'b0; endfunction

    always @(negedge clk) if (!rst) begin
        if (s_valid && s_ready) sent = sent + 1;
        s_valid = (sent < N);
        s_data  = pat(sent);
        s_keep  = keep_f(sent);
    end

    reg sclk_d = CPOL, cs_d = 1;
    always @(posedge clk) begin
        sclk_d <= sclk; cs_d <= cs_n;
        if (!rst) begin
            if (cs_n && sclk !== CPOL) begin errs = errs + 1; $display("sclk not idle"); end
            if (cs_d && !cs_n) cs_falls = cs_falls + 1;
            if (!cs_n && sclk !== sclk_d) edges = edges + 1;
            if (m_valid) begin
                if (m_data !== pat(got)) begin
                    errs = errs + 1;
                    $display("[%0d%0d/%0d nb=%0d lsb=%0d] idx %0d got %h exp %h", CPOL, CPHA, DIV, NB, LSB, got, m_data, pat(got));
                end
                if (edges != 2*NB) begin
                    errs = errs + 1; $display("[%0d%0d/%0d nb=%0d] edges %0d", CPOL, CPHA, DIV, NB, edges);
                end
                edges = 0;
                got = got + 1;
            end
        end
    end

    initial begin
        done = 0; errs = 0;
        wait (!rst);
        wait (got == N);
        repeat (4) @(posedge clk);
        // bursts: 4-word frames -> N/4 chip-select assertions; otherwise one per word
        if (cs_falls != (BURST ? N/4 : N)) begin errs = errs + 1; $display("cs frames %0d", cs_falls); end
        done = 1;
    end
endmodule

module tb_spi_master;
    reg clk = 0, rst = 1;
    always #5 clk = ~clk;
    wire [8:0] d; wire [31:0] e [0:8];
    wire [31:0] e0, e1, e2, e3, e4, e5, e6, e7, e8;

    spi_chk #(.CPOL(0), .CPHA(0), .DIV(2),  .NB(8),  .LSB(0)) c0 (clk, rst, d[0], e0);
    spi_chk #(.CPOL(0), .CPHA(1), .DIV(2),  .NB(8),  .LSB(1)) c1 (clk, rst, d[1], e1);
    spi_chk #(.CPOL(1), .CPHA(0), .DIV(3),  .NB(16), .LSB(0)) c2 (clk, rst, d[2], e2);
    spi_chk #(.CPOL(1), .CPHA(1), .DIV(5),  .NB(12), .LSB(1)) c3 (clk, rst, d[3], e3);
    spi_chk #(.CPOL(0), .CPHA(0), .DIV(4),  .NB(32), .LSB(0)) c4 (clk, rst, d[4], e4);
    spi_chk #(.CPOL(1), .CPHA(1), .DIV(2),  .NB(5),  .LSB(0)) c5 (clk, rst, d[5], e5);
    spi_chk #(.CPOL(0), .CPHA(1), .DIV(7),  .NB(24), .LSB(1)) c6 (clk, rst, d[6], e6);
    spi_chk #(.CPOL(0), .CPHA(0), .DIV(3),  .NB(8),  .LSB(0), .BURST(1)) c7 (clk, rst, d[7], e7);
    spi_chk #(.CPOL(1), .CPHA(0), .DIV(2),  .NB(2),  .LSB(1), .BURST(1)) c8 (clk, rst, d[8], e8);

    initial begin
        repeat (5) @(posedge clk); rst = 0;
        fork : w
            begin wait (&d); disable w; end
            begin #30000000; $display("TIMEOUT"); disable w; end
        join
        if ((&d) && (e0|e1|e2|e3|e4|e5|e6|e7|e8) == 0) $display("TEST PASSED (spi_master, 9 run-time configs)");
        else $display("TEST FAILED (done=%b errs=%0d %0d %0d %0d %0d %0d %0d %0d %0d)", d, e0, e1, e2, e3, e4, e5, e6, e7, e8);
        $finish;
    end
endmodule
