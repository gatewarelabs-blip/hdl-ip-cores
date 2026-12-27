`timescale 1ns/1ps
module tb_timer;

    reg aclk = 0, aresetn = 0;
    always #5 aclk = ~aclk;
    reg  [7:0]  awaddr = 0, araddr = 0;
    reg         awvalid = 0, wvalid = 0, arvalid = 0;
    reg  [31:0] wdata = 0;
    reg  [3:0]  wstrb = 4'hF;
    wire        awready, wready, bvalid, arready, rvalid;
    wire [1:0]  bresp, rresp;
    wire [31:0] rdata;
    wire        bready = 1'b1, rready = 1'b1;
    `define AXI .aclk(aclk), .aresetn(aresetn), .awaddr(awaddr), .awvalid(awvalid), .awready(awready), \
        .wdata(wdata), .wstrb(wstrb), .wvalid(wvalid), .wready(wready), .bresp(bresp), .bvalid(bvalid), .bready(bready), \
        .araddr(araddr), .arvalid(arvalid), .arready(arready), .rdata(rdata), .rresp(rresp), .rvalid(rvalid), .rready(rready)

    integer errors = 0, checks = 0;
    reg [31:0] rd;
    reg [1:0]  rs;

    task check(input [255:0] name, input [31:0] got, input [31:0] exp);
        begin
            checks = checks + 1;
            if (got !== exp) begin
                errors = errors + 1;
                if (errors < 20) $display("%0s: got %h expected %h (t=%0t)", name, got, exp, $time);
            end
        end
    endtask

    task wr_s(input [7:0] a, input [31:0] d, input [3:0] s);
        begin
            @(negedge aclk);
            awaddr = a; wdata = d; wstrb = s; awvalid = 1; wvalid = 1;
            @(posedge aclk); while (!awready) @(posedge aclk);
            @(negedge aclk); awvalid = 0; wvalid = 0;
            rs = bresp;
            if (!bvalid) begin errors = errors + 1; $display("no bvalid"); end
        end
    endtask
    task wr(input [7:0] a, input [31:0] d);
        wr_s(a, d, 4'hF);
    endtask
    task rdw(input [7:0] a);
        begin
            @(negedge aclk); araddr = a; arvalid = 1;
            @(posedge aclk); while (!arready) @(posedge aclk);
            @(negedge aclk); arvalid = 0;
            rd = rdata; rs = rresp;
            if (!rvalid) begin errors = errors + 1; $display("no rvalid"); end
        end
    endtask
    task expect_reg(input [255:0] name, input [7:0] a, input [31:0] exp);
        begin rdw(a); check(name, rd, exp); end
    endtask
    task reset;
        begin
            @(negedge aclk); aresetn = 0; repeat (4) @(negedge aclk); aresetn = 1; @(negedge aclk);
        end
    endtask

    reg  capture_in = 0;
    wire tick_out, irq;
    timer dut (`AXI, .capture_in(capture_in), .tick_out(tick_out), .irq(irq));
    integer lo, hi, n, psc, per, k, last_t, cyc = 0, ticks = 0, gap = 0;
    always @(posedge aclk) begin
        cyc = cyc + 1;
        if (tick_out) begin gap = cyc - last_t; last_t = cyc; ticks = ticks + 1; end
    end

    initial begin

        reset;
        expect_reg("period reset", 8'h08, 32'hFFFF_FFFF);
        for (n = 0; n < 8; n = n + 1) begin
            psc = n % 4; per = 2 + ($urandom % 20);
            wr(8'h00, 0); wr(8'h0C, 0); wr(8'h10, 3); wr(8'h04, psc); wr(8'h08, per);
            ticks = 0;
            wr(8'h00, 3);                                   // run, auto reload
            repeat ((psc+1)*(per+1)*4 + 5) @(negedge aclk);
            check("tick period", gap, (psc+1)*(per+1));
            check("ticks seen", ticks >= 4, 1);
        end
        // one shot with interrupt
        wr(8'h00, 0); wr(8'h0C, 0); wr(8'h10, 3); wr(8'h04, 0); wr(8'h08, 9);
        ticks = 0; wr(8'h00, 5);
        repeat (60) @(negedge aclk);
        check("one shot ticks once", ticks, 1);
        check("irq", irq, 1);
        expect_reg("stopped", 8'h00, 4);
        expect_reg("status", 8'h10, 1);
        expect_reg("count zero", 8'h0C, 0);
        wr(8'h10, 1); repeat (2) @(negedge aclk); check("irq clear", irq, 0);
        // input capture
        wr(8'h08, 32'hFFFF_FFFF); wr(8'h0C, 1000); wr(8'h00, 32'h9);
        repeat (20) @(negedge aclk);
        capture_in = 1; repeat (6) @(negedge aclk); capture_in = 0;
        rdw(8'h14); check("capture range", (rd >= 1018 && rd <= 1026), 1);
        check("capture irq", irq, 1);
        expect_reg("capture status", 8'h10, 2);
        rdw(8'h0C); k = rd; rdw(8'h0C); check("counting", rd - k, 2);
        rdw(8'h24); check("unmapped resp", rs, 2);
        // interval statistics against a random pulse train
        wr(8'h18, 0); expect_reg("min reset", 8'h1C, 32'hFFFF_FFFF); expect_reg("max reset", 8'h20, 0);
        lo = 1000; hi = 0;
        for (n = 0; n < 40; n = n + 1) begin
            per = 4 + ($urandom % 60);
            @(negedge aclk); capture_in = 1; repeat (2) @(negedge aclk); capture_in = 0;
            repeat (per - 3) @(negedge aclk);
            if (n < 39) begin if (per < lo) lo = per; if (per > hi) hi = per; end
            if (n == 38) k = per;
        end
        repeat (8) @(negedge aclk);
        expect_reg("last interval", 8'h18, k); expect_reg("min interval", 8'h1C, lo); expect_reg("max interval", 8'h20, hi);

        if (errors == 0) $display("TEST PASSED (timer, %0d checks)", checks);
        else             $display("TEST FAILED (%0d errors in %0d checks)", errors, checks);
        $finish;
    end
    initial begin #2000000; $display("TIMEOUT"); $finish; end
endmodule
