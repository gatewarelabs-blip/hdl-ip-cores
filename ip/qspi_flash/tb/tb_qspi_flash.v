// Testbench for qspi_flash (basic): every read mode, hardware program/erase/status, reads issued
// while the flash is busy, and a reset in the middle of an erase. The flash is the behavioural
// model in spi_nor_model.v; FPGA pad delays are added so the input sample point is exercised.
`timescale 1ns/1ps
module tb_qspi_one #(
    parameter [63:0] MODE = "QUAD_IO", parameter AB = 3, parameter DIV = 2, parameter PQ = 0, parameter ID = 0) (
    input wire go, output reg done, output integer errors, output integer checks);
    localparam real TCO = 3.0, TIN = 1.0;            // clk-to-pad and pad-to-register delay
    reg clk = 0;
    always #1.667 clk = ~clk;
    reg rst = 1;
    reg marv = 0, mrr = 0, mawv = 0, mwv = 0, mbr = 1;
    reg [31:0] mara = 0;
    wire marr, mrv, mawr, mwr, mbv;
    wire [31:0] mrd;
    wire [1:0] mrresp, mbresp, rbresp, rrresp;
    reg rawv = 0, rwv = 0, rarv = 0;
    reg [8:0] rawa = 0, rara = 0;
    reg [31:0] rwd = 0;
    wire rawr, rwr, rbv, rarr, rrv;
    wire [31:0] rrd;
    wire sck, csn;
    wire [3:0] io_o, io_oe;
    wire [3:0] pad;
    reg sck_p = 0, csn_p = 1;
    reg [3:0] o_p = 0, oe_p = 0, io_in = 4'hF;
    always @(sck)   sck_p <= #(TCO) sck;
    always @(csn)   csn_p <= #(TCO) csn;
    always @(io_o)  o_p   <= #(TCO) io_o;
    always @(io_oe) oe_p  <= #(TCO) io_oe;
    always @(pad)   io_in <= #(TIN) pad;
    genvar g;
    generate for (g = 0; g < 4; g = g + 1) begin : pads
        assign pad[g] = oe_p[g] ? o_p[g] : 1'bz;
        pullup (pad[g]);
    end endgenerate

    qspi_flash #(.READ_MODE(MODE), .ADDR_BYTES(AB), .CLK_DIV(DIV), .PROG_QUAD(PQ),
        .CMD_READ_SINGLE(AB == 4 ? 8'h0C : 8'h0B), .CMD_READ_QUAD_IO(AB == 4 ? 8'hEC : 8'hEB),
        .CMD_PROGRAM(AB == 4 ? 8'h12 : 8'h02), .CMD_ERASE_SECTOR(AB == 4 ? 8'h21 : 8'h20),
        .CMD_ERASE_BLOCK(AB == 4 ? 8'hDC : 8'hD8)) dut (
        .clk(clk), .rst(rst),
        .s_mem_arvalid(marv), .s_mem_arready(marr), .s_mem_araddr(mara), .s_mem_rvalid(mrv), .s_mem_rready(mrr),
        .s_mem_rdata(mrd), .s_mem_rresp(mrresp), .s_mem_awvalid(mawv), .s_mem_awready(mawr), .s_mem_wvalid(mwv),
        .s_mem_wready(mwr), .s_mem_bvalid(mbv), .s_mem_bready(mbr), .s_mem_bresp(mbresp),
        .s_reg_awvalid(rawv), .s_reg_awready(rawr), .s_reg_awaddr(rawa), .s_reg_wvalid(rwv), .s_reg_wready(rwr),
        .s_reg_wdata(rwd), .s_reg_bvalid(rbv), .s_reg_bready(1'b1), .s_reg_bresp(rbresp),
        .s_reg_arvalid(rarv), .s_reg_arready(rarr), .s_reg_araddr(rara), .s_reg_rvalid(rrv), .s_reg_rready(1'b1),
        .s_reg_rdata(rrd), .s_reg_rresp(rrresp),
        .qspi_sck(sck), .qspi_cs_n(csn), .qspi_io_o(io_o), .qspi_io_oe(io_oe), .qspi_io_i(io_in));

    spi_nor_model #(.QE_INIT(0)) flash (.sck(sck_p), .cs_n(csn_p), .io(pad));

    reg [7:0] shadow [0:262143];
    integer i, k;

    task wr(input [8:0] a, input [31:0] d);
        begin
            @(negedge clk) rawa = a; rwd = d; rawv = 1; rwv = 1;
            @(posedge clk); while (!rawr) @(posedge clk);
            @(negedge clk) rawv = 0; rwv = 0;
        end
    endtask
    task rd(input [8:0] a, output [31:0] d);
        begin
            @(negedge clk) rara = a; rarv = 1;
            @(posedge clk); while (!rarr) @(posedge clk);
            @(negedge clk) rarv = 0;
            while (!rrv) @(negedge clk);
            d = rrd;
        end
    endtask
    task check(input [31:0] got, input [31:0] want, input [255:0] what);
        begin
            checks = checks + 1;
            if (got !== want) begin
                errors = errors + 1;
                if (errors < 6) $display("[%0d] %0s: got %h want %h at %0t", ID, what, got, want, $time);
            end
        end
    endtask
    task xip(input [31:0] a);
        reg [31:0] want;
        integer b;
        begin
            @(negedge clk) mara = a; marv = 1;
            @(posedge clk); while (!marr) @(posedge clk);
            @(negedge clk) marv = 0;
            while (!mrv) @(negedge clk);
            repeat ($random & 3) @(negedge clk);
            b = a & 32'h3FFFC;
            want = {shadow[b+3], shadow[b+2], shadow[b+1], shadow[b]};
            check(mrd, want, "XIP read");
            mrr = 1; @(negedge clk) mrr = 0;
        end
    endtask
    task wait_op(input want_err);
        reg [31:0] s;
        begin
            rd(9'h004, s);
            while (s[0]) rd(9'h004, s);
            check(s[2], want_err, "error flag");
        end
    endtask
    task op(input integer code);
        begin wr(9'h000, code); wait_op(0); end
    endtask
    task program_(input [31:0] a, input integer len);
        reg [31:0] w;
        begin
            for (k = 0; k < (len + 3) / 4; k = k + 1) begin
                w = $random;
                wr(9'h100 + 4 * k, w);
                for (i = 0; i < 4; i = i + 1)
                    if (4 * k + i < len) shadow[a + 4 * k + i] = shadow[a + 4 * k + i] & w[8*i +: 8];
            end
            wr(9'h008, a); wr(9'h00C, len);
            wr(9'h000, 1);
        end
    endtask
    task erase(input integer code, input [31:0] a, input integer size);
        integer j;
        begin
            for (j = a - (a % size); j < a - (a % size) + size; j = j + 1) shadow[j] = 8'hFF;
            wr(9'h008, a); wr(9'h000, code);
        end
    endtask

    reg [31:0] r;
    integer m;
    initial begin
        done = 0; errors = 0; checks = 0;
        wait (go);
        for (m = 0; m < 262144; m = m + 1) begin
            shadow[m] = (m < 8192) ? $random : 8'hFF;
            flash.mem[m] = shadow[m];
        end
        repeat (5) @(negedge clk);
        rst = 0;
        wait_op(0);                                                  // start-up sequence
        op(7); rd(9'h010, r); check(r, 32'h1240EF, "JEDEC ID");
        wr(9'h014, 32'h02); op(6);                                   // set quad enable
        op(5); rd(9'h004, r); check(r[23:16], 8'h02, "status register 2");

        for (m = 0; m < 20; m = m + 1) xip(m * 4);                   // sequential
        for (m = 0; m < 20; m = m + 1) xip(($random & 32'h1FFF) | (m[0] << 1));
        // program part of an erased page, then a whole page
        program_(32'h10010, 23); wait_op(0);
        for (m = 0; m < 8; m = m + 1) xip(32'h10010 + 4 * m);
        program_(32'h10100, 256); wait_op(0);
        for (m = 0; m < 66; m = m + 1) xip(32'h100FC + 4 * m);
        // read issued while programming: it must wait and return the new data
        program_(32'h10200, 8); xip(32'h10200); xip(32'h10204); wait_op(0);
        erase(2, 32'h1004, 4096); xip(32'h1004); xip(32'h0FFC); xip(32'h2000); wait_op(0);
        erase(3, 32'h10000, 65536); xip(32'h10100); wait_op(0);
        // rejected requests
        wr(9'h008, 32'h100F0); wr(9'h00C, 17); wr(9'h000, 1); rd(9'h004, r); check(r[2], 1, "page crossing rejected");
        wr(9'h008, 32'h2000); wr(9'h000, 2); wr(9'h000, 4); rd(9'h004, r); check(r[2], 1, "command while busy rejected");
        for (m = 0; m < 4096; m = m + 1) shadow[32'h2000 + m] = 8'hFF;
        rd(9'h004, r); while (r[0]) rd(9'h004, r);
        xip(32'h2000);
        // writes to the XIP window answer with an error
        @(negedge clk) mawv = 1; mwv = 1;
        @(posedge clk); while (!mawr) @(posedge clk);
        #0.1 mawv = 0; mwv = 0;
        @(negedge clk); check({30'd0, mbresp}, 2, "XIP window write");
        // reset in the middle of an erase: reads afterwards must still be right
        erase(2, 32'h0000, 4096);
        wait (flash.busy); repeat (100) @(negedge clk);
        rst = 1; repeat (4) @(negedge clk); rst = 0;
        xip(32'h0010); xip(32'h1FF0);
        for (m = 0; m < 4096; m = m + 1) shadow[m] = 8'hFF;
        // chip erase
        for (m = 0; m < 262144; m = m + 1) shadow[m] = 8'hFF;
        wr(9'h000, 4); xip(32'h10100); wait_op(0);
        check(flash.violations, 0, "protocol violations in the flash model");
        done = 1;
    end
endmodule

module tb_qspi_flash;
    // copies of one instance's signals, for scripts/gen_waves.py
    wire        clk           = t2.clk;
    wire        s_mem_arvalid = t2.marv;
    wire [31:0] s_mem_araddr  = t2.mara;
    wire        s_mem_rvalid  = t2.mrv;
    wire [31:0] s_mem_rdata   = t2.mrd;
    wire        qspi_cs_n     = t2.csn;
    wire        out_sck       = t2.sck;
    wire [3:0]  io_data       = t2.pad;
    reg go = 0;
    wire [4:0] done;
    wire [31:0] e0, e1, e2, e3, e4, n0, n1, n2, n3, n4;
    tb_qspi_one #(.MODE("SINGLE"),   .DIV(2), .ID(0)) t0 (.go(go), .done(done[0]), .errors(e0), .checks(n0));
    tb_qspi_one #(.MODE("QUAD_OUT"), .DIV(2), .ID(1), .PQ(1)) t1 (.go(go), .done(done[1]), .errors(e1), .checks(n1));
    tb_qspi_one #(.MODE("QUAD_IO"),  .DIV(2), .ID(2)) t2 (.go(go), .done(done[2]), .errors(e2), .checks(n2));
    tb_qspi_one #(.MODE("QUAD_IO"),  .DIV(3), .ID(3)) t3 (.go(go), .done(done[3]), .errors(e3), .checks(n3));
    tb_qspi_one #(.MODE("QUAD_IO"),  .DIV(2), .AB(4), .ID(4)) t4 (.go(go), .done(done[4]), .errors(e4), .checks(n4));
    initial begin
        #1 go = 1;
        wait (&done);
        if (e0 + e1 + e2 + e3 + e4 == 0)
            $display("TEST PASSED (%0d checks over 5 configurations)", n0 + n1 + n2 + n3 + n4);
        else $display("TEST FAILED (%0d errors: %0d %0d %0d %0d %0d)", e0 + e1 + e2 + e3 + e4, e0, e1, e2, e3, e4);
        $finish;
    end
    initial begin #3000000; $display("TIMEOUT"); $finish; end
endmodule
