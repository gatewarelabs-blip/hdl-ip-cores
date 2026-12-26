`timescale 1ns/1ps
module tb_pwm;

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

    wire [3:0] pwm_out;
    pwm #(.CHANNELS(4), .CW(16)) dut (`AXI, .pwm_out(pwm_out));
    integer hi [0:3];
    integer n, c, clocks, t, per, psc, mode, pol, d0, d1, d2, d3;
    integer duty [0:3];

    // count high clocks of every channel over one whole period
    task measure(input integer len);
        integer k, j;
        begin
            for (j = 0; j < 4; j = j + 1) hi[j] = 0;
            for (k = 0; k < len; k = k + 1) begin
                @(negedge aclk);
                for (j = 0; j < 4; j = j + 1) hi[j] = hi[j] + pwm_out[j];
            end
        end
    endtask

    initial begin

        reset;
        check("idle low", pwm_out, 0);
        wr(8'h0C, 4'b1010); @(negedge aclk); check("idle polarity", pwm_out, 4'b1010);
        for (n = 0; n < 24; n = n + 1) begin
            mode = n % 2;
            psc  = (n / 2) % 3;
            per  = 3 + ($urandom % 14);
            pol  = $urandom % 16;
            for (c = 0; c < 4; c = c + 1) duty[c] = $urandom % (per + 2);
            if (n < 2) begin duty[0] = 0; duty[1] = per; duty[2] = 1; duty[3] = per - 1; end
            wr(8'h00, 0);
            wr(8'h04, psc); wr(8'h08, per); wr(8'h0C, pol);
            for (c = 0; c < 4; c = c + 1) wr(8'h10 + 4*c, duty[c]);
            expect_reg("duty readback", 8'h14, duty[1]);
            wr(8'h00, {mode[0], 1'b1});
            clocks = (psc + 1) * per * (mode ? 2 : 1);
            repeat (clocks + 4) @(negedge aclk);
            measure(clocks * 3);
            for (c = 0; c < 4; c = c + 1) begin
                t = (duty[c] > per ? per : duty[c]) * (psc + 1) * (mode ? 2 : 1);
                if (pol[c]) t = clocks - t;
                check("duty cycle", hi[c], 3 * t);
            end
        end
        // glitch-free update: every pulse must be the old width or the new width
        wr(8'h00, 0); wr(8'h04, 0); wr(8'h08, 20); wr(8'h0C, 0); wr(8'h10, 15); wr(8'h00, 1);
        fork
            begin repeat (47) @(negedge aclk); wr(8'h10, 4); end
            begin : mon
                integer w, seen_new;
                w = 0; seen_new = 0;
                repeat (200) begin
                    @(negedge aclk);
                    if (pwm_out[0]) w = w + 1;
                    else if (w != 0) begin
                        if (w != 15 && w != 4) check("glitch free", w, 4);
                        if (w == 4) seen_new = 1;
                        w = 0;
                    end
                end
                check("new duty seen", seen_new, 1);
            end
        join
        wr(8'h00, 0); repeat (3) @(negedge aclk); check("disable", pwm_out, 0);
        rdw(8'h20); check("unmapped resp", rs, 2);
        // fractional duty: over 16 periods the high time is exactly 16*DUTY + FRAC steps
        for (n = 0; n < 12; n = n + 1) begin
            mode = n % 2; psc = n % 3; per = 5 + ($urandom % 8); d0 = $urandom % per; d1 = $urandom % 16;
            wr(8'h00, 0); wr(8'h04, psc); wr(8'h08, per); wr(8'h0C, 0); wr(8'h10, d0); wr(8'h30, d1);
            expect_reg("frac readback", 8'h30, d1);
            wr(8'h00, {mode[0], 1'b1});
            clocks = (psc + 1) * per * (mode ? 2 : 1);
            repeat (clocks * 2 + 4) @(negedge aclk);
            measure(clocks * 16);
            check("dithered duty", hi[0], (16 * d0 + d1) * (psc + 1) * (mode ? 2 : 1));
        end
        wr(8'h00, 0);

        if (errors == 0) $display("TEST PASSED (pwm, %0d checks)", checks);
        else             $display("TEST FAILED (%0d errors in %0d checks)", errors, checks);
        $finish;
    end
    initial begin #2000000; $display("TIMEOUT"); $finish; end
endmodule
