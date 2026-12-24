`timescale 1ns/1ps
// spi_master <-> spi_slave: all four modes, several dividers, word lengths, bit
// orders, and cs_n bursts (several words per chip-select frame). Checks both
// directions word by word, miso_oe, and that the slave frames words correctly.
module spi_pair_chk #(
    parameter CPOL = 0, parameter CPHA = 0, parameter DIV = 8, parameter NB = 8,
    parameter LSB = 0, parameter BURST = 0
) (
    input wire clk, input wire rst, output reg done, output reg [31:0] errs
);
    localparam DW = 32;
    localparam N = 40;
    localparam [DW-1:0] MASK = {DW{1'b1}} >> (DW - NB);

    function [DW-1:0] pat;  input integer i; pat  = ((i * 73 + 29) ^ (i << 3) ^ (i * 32'h01010101)) & MASK; endfunction
    function [DW-1:0] tpat; input integer i; tpat = ((i * 41 + 7) ^ (i << 5) ^ (i * 32'h10203040)) & MASK; endfunction
    function keep_f; input integer i; keep_f = BURST ? ((i % 4) != 3) : 1'b0; endfunction

    reg  [DW-1:0] s_data = 0;
    reg           s_valid = 0, s_keep = 0;
    wire          s_ready, m_valid, sclk, mosi, cs_n, miso, miso_oe;
    wire [DW-1:0] m_data;
    wire          rx_valid;
    wire [DW-1:0] rx_data;
    reg  [DW-1:0] tx_data;

    spi_master #(.DW(DW)) mst (
        .clk(clk), .rst(rst), .cfg_div(DIV[15:0]), .cfg_cpol(CPOL[0]), .cfg_cpha(CPHA[0]),
        .cfg_bits(NB[5:0]), .cfg_lsb_first(LSB[0]),
        .s_valid(s_valid), .s_data(s_data), .s_cs_keep(s_keep), .s_ready(s_ready),
        .m_valid(m_valid), .m_data(m_data), .sclk(sclk), .mosi(mosi), .cs_n(cs_n),
        .miso(miso_oe ? miso : 1'b1));
    spi_slave #(.DW(DW)) slv (
        .clk(clk), .rst(rst), .cfg_cpol(CPOL[0]), .cfg_cpha(CPHA[0]), .cfg_bits(NB[5:0]),
        .cfg_lsb_first(LSB[0]), .sclk(sclk), .mosi(mosi), .cs_n(cs_n), .miso(miso), .miso_oe(miso_oe),
        .tx_data(tx_data), .rx_valid(rx_valid), .rx_data(rx_data));

    integer sent = 0, mgot = 0, sgot = 0;
    initial begin done = 0; errs = 0; tx_data = tpat(0); end

    always @(negedge clk) if (!rst) begin
        if (s_valid && s_ready) sent = sent + 1;
        s_valid = (sent < N);
        s_data  = pat(sent);
        s_keep  = keep_f(sent);
    end

    // slave side: check received word, then present the next word to send
    always @(posedge clk) if (!rst) begin
        if (rx_valid) begin
            if (rx_data !== pat(sgot)) begin
                errs = errs + 1;
                if (errs < 5) $display("[%0d%0d/%0d nb=%0d lsb=%0d b=%0d] slave rx %0d got %h exp %h", CPOL, CPHA, DIV, NB, LSB, BURST, sgot, rx_data, pat(sgot));
            end
            sgot = sgot + 1;
            tx_data <= tpat(sgot);
        end
        if (m_valid) begin
            if (m_data !== tpat(mgot)) begin
                errs = errs + 1;
                if (errs < 5) $display("[%0d%0d/%0d nb=%0d lsb=%0d b=%0d] master rx %0d got %h exp %h", CPOL, CPHA, DIV, NB, LSB, BURST, mgot, m_data, tpat(mgot));
            end
            mgot = mgot + 1;
        end
        if (cs_n && miso_oe && sgot > 0 && !rx_valid) begin end
    end
    // miso must be released while cs_n is high (after the synchroniser delay)
    reg [3:0] csh = 0;
    always @(posedge clk) begin
        csh <= cs_n ? ((csh == 4'hF) ? csh : csh + 1'b1) : 4'd0;
        if (csh >= 4'd6 && miso_oe) begin errs = errs + 1; if (errs < 5) $display("miso_oe high while not selected"); end
    end

    initial begin
        wait (!rst);
        wait (sgot >= N && mgot >= N);
        repeat (20) @(posedge clk);
        done = 1;
    end
endmodule

module tb_spi_slave;
    reg clk = 0, rst = 1;
    always #5 clk = ~clk;
    wire [11:0] d; wire [31:0] e [0:11];
    spi_pair_chk #(.CPOL(0), .CPHA(0), .DIV(8),  .NB(8))              c0  (clk, rst, d[0],  e[0]);
    spi_pair_chk #(.CPOL(0), .CPHA(1), .DIV(8),  .NB(8))              c1  (clk, rst, d[1],  e[1]);
    spi_pair_chk #(.CPOL(1), .CPHA(0), .DIV(8),  .NB(8))              c2  (clk, rst, d[2],  e[2]);
    spi_pair_chk #(.CPOL(1), .CPHA(1), .DIV(8),  .NB(8))              c3  (clk, rst, d[3],  e[3]);
    spi_pair_chk #(.CPOL(0), .CPHA(0), .DIV(10), .NB(16), .LSB(1))    c4  (clk, rst, d[4],  e[4]);
    spi_pair_chk #(.CPOL(0), .CPHA(1), .DIV(9),  .NB(5),  .LSB(1))    c5  (clk, rst, d[5],  e[5]);
    spi_pair_chk #(.CPOL(1), .CPHA(0), .DIV(12), .NB(32))             c6  (clk, rst, d[6],  e[6]);
    spi_pair_chk #(.CPOL(1), .CPHA(1), .DIV(8),  .NB(13), .LSB(1))    c7  (clk, rst, d[7],  e[7]);
    spi_pair_chk #(.CPOL(0), .CPHA(0), .DIV(8),  .NB(8),  .BURST(1))  c8  (clk, rst, d[8],  e[8]);
    spi_pair_chk #(.CPOL(0), .CPHA(1), .DIV(8),  .NB(8),  .BURST(1))  c9  (clk, rst, d[9],  e[9]);
    spi_pair_chk #(.CPOL(1), .CPHA(0), .DIV(10), .NB(12), .BURST(1))  c10 (clk, rst, d[10], e[10]);
    spi_pair_chk #(.CPOL(1), .CPHA(1), .DIV(10), .NB(6),  .BURST(1), .LSB(1)) c11 (clk, rst, d[11], e[11]);
    integer i; reg [31:0] tot;
    initial begin
        repeat (5) @(posedge clk); rst = 0;
        wait (&d);
        tot = 0; for (i = 0; i < 12; i = i + 1) tot = tot | e[i];
        if (tot == 0) $display("TEST PASSED (spi_slave: 4 modes, widths 5..32, both bit orders, bursts, both directions)");
        else begin
            $display("TEST FAILED"); for (i = 0; i < 12; i = i + 1) if (e[i] != 0) $display("  config %0d: %0d errors", i, e[i]);
        end
        $finish;
    end
    initial begin #50000000; $display("TIMEOUT d=%b", d); $finish; end
endmodule
