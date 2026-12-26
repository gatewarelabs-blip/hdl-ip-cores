`timescale 1ns/1ps
module tb_gpio;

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

    reg  [15:0] gpio_in = 16'h0000;
    wire [15:0] gpio_out, gpio_oe;
    wire        irq;
    gpio #(.WIDTH(16)) dut (`AXI, .gpio_in(gpio_in), .gpio_out(gpio_out), .gpio_oe(gpio_oe), .irq(irq));
    integer n; reg [15:0] model, v, prev; reg [31:0] t0;

    initial begin

        reset;
        expect_reg("out reset", 8'h00, 0); check("oe reset", gpio_oe, 0);
        wr(8'h04, 32'h0000_00FF); check("oe", gpio_oe, 16'h00FF);
        wr(8'h00, 32'h0000_A5A5); check("out", gpio_out, 16'hA5A5);
        wr_s(8'h00, 32'h0000_1234, 4'b0001); check("byte strobe", gpio_out, 16'hA534);
        model = 16'hA534;
        for (n = 0; n < 60; n = n + 1) begin
            v = $random;
            case (n % 4)
                0: begin wr(8'h00, v); model = v; end
                1: begin wr(8'h18, v); model = model | v; end
                2: begin wr(8'h1C, v); model = model & ~v; end
                3: begin wr(8'h20, v); model = model ^ v; end
            endcase
            check("set/clr/toggle", gpio_out, model);
            expect_reg("out readback", 8'h00, model);
        end
        gpio_in = 16'h3C5A; repeat (4) @(negedge aclk);
        expect_reg("in", 8'h08, 16'h3C5A);
        expect_reg("no status while disabled", 8'h14, 0);
        check("irq idle", irq, 0);
        gpio_in = 0; repeat (4) @(negedge aclk);
        wr(8'h0C, 32'h0001); wr(8'h10, 32'h0002);          // rise on pin 0, fall on pin 1
        gpio_in = 16'h0003; repeat (6) @(negedge aclk);
        expect_reg("rise only pin0", 8'h14, 1); check("irq", irq, 1);
        wr(8'h14, 1); repeat (2) @(negedge aclk); check("irq cleared", irq, 0);
        gpio_in = 16'h0000; repeat (6) @(negedge aclk);
        expect_reg("fall only pin1", 8'h14, 2);
        wr(8'h14, 32'hFFFF);
        expect_reg("cleared", 8'h14, 0);
        rdw(8'h40); check("unmapped read resp", rs, 2); check("unmapped data", rd, 0);
        wr(8'h40, 5); check("unmapped write resp", rs, 2);


        // edge recorder: pins and spacing in clocks, pop on read, overflow, flush
        reset; wr(8'h0C, 32'h0007); wr(8'h10, 32'h0007);
        expect_reg("log empty", 8'h24, 0);
        @(negedge aclk); gpio_in = 1; repeat (10) @(negedge aclk); gpio_in = 3; repeat (7) @(negedge aclk); gpio_in = 2;
        repeat (6) @(negedge aclk);
        expect_reg("log level", 8'h24, 3);
        rdw(8'h28); t0 = rd; expect_reg("pins 0", 8'h2C, 1);
        rdw(8'h28); check("gap 1", rd - t0, 10); t0 = rd; expect_reg("pins 1", 8'h2C, 3);
        rdw(8'h28); check("gap 2", rd - t0, 7); expect_reg("pins 2", 8'h2C, 2);
        expect_reg("log drained", 8'h24, 0); expect_reg("empty pins", 8'h2C, 0);
        for (n = 0; n < 40; n = n + 1) begin gpio_in = gpio_in ^ 16'h4; @(negedge aclk); end
        repeat (4) @(negedge aclk);
        expect_reg("overflow", 8'h24, 32'h110);
        wr(8'h24, 32'h100); expect_reg("overflow clear", 8'h24, 32'h010);
        wr(8'h24, 32'h8000_0000); expect_reg("flush", 8'h24, 0);

        if (errors == 0) $display("TEST PASSED (gpio, %0d checks)", checks);
        else             $display("TEST FAILED (%0d errors in %0d checks)", errors, checks);
        $finish;
    end
    initial begin #2000000; $display("TIMEOUT"); $finish; end
endmodule
