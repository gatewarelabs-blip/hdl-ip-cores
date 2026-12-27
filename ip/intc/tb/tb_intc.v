`timescale 1ns/1ps
module tb_intc;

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

    reg  [7:0] irq_in = 0;
    wire       irq_out;
    intc #(.N(8)) dut (`AXI, .irq_in(irq_in), .irq_out(irq_out));
    integer n, k;
    reg [7:0] en, edg, lv, latched, pend, newv;
    reg [31:0] exp_claim;

    initial begin

        reset;
        check("idle", irq_out, 0);
        lv = 0; latched = 0;
        for (n = 0; n < 150; n = n + 1) begin
            en = $urandom; edg = $urandom;
            irq_in = 0; repeat (4) @(negedge aclk);
            wr(8'h08, edg); wr(8'h00, en);
            wr(8'h04, 8'hFF);
            latched = 0;
            newv = $urandom; irq_in = newv; repeat (5) @(negedge aclk);
            latched = newv & edg;
            if (n % 3 == 0) begin k = $urandom % 8; wr(8'h14, 1 << k); latched = latched | (8'd1 << k); end
            if (n % 4 == 0) begin irq_in = 0; repeat (5) @(negedge aclk); newv = 0; end
            pend = latched | (newv & ~edg);
            exp_claim = 0;
            for (k = 7; k >= 0; k = k - 1) if (pend[k] && en[k]) exp_claim = k + 1;
            expect_reg("pending", 8'h04, pend);
            expect_reg("claim", 8'h10, exp_claim);
            expect_reg("raw", 8'h0C, newv);
            check("irq_out", irq_out, |(pend & en));
        end
        rdw(8'h20); check("unmapped resp", rs, 2);
        // overrun: second edge on a pending source
        reset; wr(8'h08, 8'h03); irq_in = 0; repeat (4) @(negedge aclk); wr(8'h04, 8'hFF); wr(8'h18, 8'hFF);
        irq_in = 8'h07; repeat (4) @(negedge aclk); irq_in = 0; repeat (4) @(negedge aclk);
        expect_reg("no overrun yet", 8'h18, 0);
        irq_in = 8'h05; repeat (5) @(negedge aclk);       // source 0 again (edge), source 2 is level
        expect_reg("overrun 0", 8'h18, 1);
        wr(8'h04, 1); irq_in = 0; repeat (4) @(negedge aclk); irq_in = 1; repeat (5) @(negedge aclk);
        wr(8'h18, 1); expect_reg("cleared, no new loss", 8'h18, 0);

        if (errors == 0) $display("TEST PASSED (intc, %0d checks)", checks);
        else             $display("TEST FAILED (%0d errors in %0d checks)", errors, checks);
        $finish;
    end
    initial begin #5000000; $display("TIMEOUT"); $finish; end
endmodule
