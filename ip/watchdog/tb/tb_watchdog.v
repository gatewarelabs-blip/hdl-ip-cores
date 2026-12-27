`timescale 1ns/1ps
module tb_watchdog;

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

    reg  por_n = 0;
    wire wdt_reset, irq;
    watchdog #(.RST_CYCLES(8)) dut (`AXI, .por_n(por_n), .wdt_reset(wdt_reset), .irq(irq));
    integer n, len;
    task wait_reset(output integer cycles);
        begin
            cycles = 0;
            while (!wdt_reset && cycles < 2000) begin @(negedge aclk); cycles = cycles + 1; end
        end
    endtask
    task pulse_len(output integer l);
        begin
            l = 0;
            while (wdt_reset) begin @(negedge aclk); l = l + 1; end
        end
    endtask

    initial begin

        repeat (3) @(negedge aclk); por_n = 1; reset;
        wr(8'h04, 100); wr(8'h0C, 60); wr(8'h00, 1);
        wr(8'h04, 5); expect_reg("timeout locked", 8'h04, 100);
        wr(8'h00, 0); expect_reg("cannot disable", 8'h00, 1);
        for (n = 0; n < 10; n = n + 1) begin
            repeat (40) @(negedge aclk);
            check("no reset while kicked", wdt_reset, 0);
            wr(8'h10, 32'hA5A5_5A5A);
        end
        check("irq low after kick", irq, 0);
        wr(8'h10, 32'h1234_5678);                      // wrong key must not restart
        wr_s(8'h10, 32'hA5A5_5A5A, 4'b0011);           // partial write must not restart
        repeat (70) @(negedge aclk); check("warning irq", irq, 1);
        wait_reset(len); check("timeout fires", wdt_reset, 1);
        pulse_len(len); check("pulse length", len, 8);
        expect_reg("status timeout", 8'h14, 1);
        expect_reg("disabled after expiry", 8'h00, 0);
        reset;                                           // system reset keeps STATUS
        expect_reg("status survives aresetn", 8'h14, 1);
        wr(8'h14, 1); expect_reg("status clear", 8'h14, 0);
        // window
        wr(8'h04, 200); wr(8'h08, 50); wr(8'h00, 1);
        repeat (60) @(negedge aclk); wr(8'h10, 32'hA5A5_5A5A); check("in window ok", wdt_reset, 0);
        repeat (10) @(negedge aclk); wr(8'h10, 32'hA5A5_5A5A); check("early kick fires", wdt_reset, 1);
        expect_reg("status early", 8'h14, 2);
        // exact timeout
        repeat (20) @(negedge aclk); reset; wr(8'h04, 30); wr(8'h00, 1);
        wait_reset(len); check("timeout cycles", len, 31);
        // wdt_reset fed back into aresetn: the pulse must keep its full length
        repeat (20) @(negedge aclk); wr(8'h04, 20); wr(8'h00, 1);
        wait_reset(len); aresetn = 0; pulse_len(len); check("pulse with feedback", len, 8); aresetn = 1;
        rdw(8'h2C); check("unmapped resp", rs, 2);
        // flight recorder
        repeat (20) @(negedge aclk); reset; wr(8'h28, 0); expect_reg("expiries cleared", 8'h28, 0);
        wr(8'h04, 50); wr(8'h00, 1); wr(8'h1C, 32'h11); wr(8'h10, 32'hA5A5_5A5A); wr(8'h1C, 32'h22);
        wait_reset(len); aresetn = 0; pulse_len(len); aresetn = 1; @(negedge aclk);
        expect_reg("checkpoint kept", 8'h20, 32'h22);
        expect_reg("count kept", 8'h24, 50);
        expect_reg("expiries", 8'h28, 1);
        expect_reg("live checkpoint reset", 8'h1C, 0);

        if (errors == 0) $display("TEST PASSED (watchdog, %0d checks)", checks);
        else             $display("TEST FAILED (%0d errors in %0d checks)", errors, checks);
        $finish;
    end
    initial begin #2000000; $display("TIMEOUT"); $finish; end
endmodule
