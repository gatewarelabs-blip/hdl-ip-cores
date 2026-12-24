`timescale 1ns/1ps
module tb_axil_regfile;
    localparam NR = 6, AW = 5;
    reg aclk = 0, aresetn = 0;
    always #5 aclk = ~aclk;

    reg  [AW-1:0] awaddr = 0, araddr = 0;
    reg           awvalid = 0, wvalid = 0, bready = 1, arvalid = 0, rready = 1;
    reg  [31:0]   wdata = 0;
    reg  [3:0]    wstrb = 4'hF;
    wire          awready, wready, bvalid, arready, rvalid;
    wire [1:0]    bresp, rresp;
    wire [31:0]   rdata;
    wire [NR*32-1:0] reg_out;
    reg  [NR*32-1:0] reg_in = 0;

    axil_regfile #(.NUM_REGS(NR), .AW(AW), .RO_MASK(6'b100000),
                   .RESET_VALUES({32'h0, 32'h0, 32'h0, 32'h0, 32'h0, 32'hCAFE0001}))
    dut (.aclk(aclk), .aresetn(aresetn),
         .awaddr(awaddr), .awvalid(awvalid), .awready(awready),
         .wdata(wdata), .wstrb(wstrb), .wvalid(wvalid), .wready(wready),
         .bresp(bresp), .bvalid(bvalid), .bready(bready),
         .araddr(araddr), .arvalid(arvalid), .arready(arready),
         .rdata(rdata), .rresp(rresp), .rvalid(rvalid), .rready(rready),
         .reg_out(reg_out), .reg_in(reg_in));

    integer errors = 0;
    reg [31:0] rd; reg [1:0] rs;

    task axi_write(input [AW-1:0] a, input [31:0] d, input [3:0] s, input integer w_delay, output [1:0] resp);
        begin
            @(negedge aclk);
            awaddr = a; awvalid = 1; wdata = d; wstrb = s; wvalid = (w_delay == 0);
            if (w_delay != 0) begin
                repeat (w_delay) @(negedge aclk);
                wvalid = 1;
            end
            @(posedge aclk); while (!(awready && wready)) @(posedge aclk);
            @(negedge aclk);
            awvalid = 0; wvalid = 0;
            if (!bvalid) begin errors = errors + 1; $display("no bvalid"); end
            resp = bresp;
        end
    endtask

    task axi_read(input [AW-1:0] a, output [31:0] d, output [1:0] resp);
        begin
            @(negedge aclk);
            araddr = a; arvalid = 1;
            @(posedge aclk); while (!arready) @(posedge aclk);
            @(negedge aclk);
            arvalid = 0;
            if (!rvalid) begin errors = errors + 1; $display("no rvalid"); end
            d = rdata; resp = rresp;
        end
    endtask

    task check(input [255:0] name, input [31:0] got, input [31:0] exp);
        if (got !== exp) begin errors = errors + 1; $display("%0s: got %h exp %h", name, got, exp); end
    endtask

    integer n;
    initial begin
        repeat (4) @(posedge aclk); aresetn = 1;

        axi_read(5'h14, rd, rs); check("RO reg reads reg_in", rd, 32'h0); // reg5 -> reg_in (0)
        reg_in[5*32 +: 32] = 32'h1234_5678;
        axi_read(5'h14, rd, rs); check("RO reg status", rd, 32'h1234_5678);
        check("RO resp", rs, 0);

        axi_read(5'h00, rd, rs); check("reset value", rd, 32'hCAFE0001);

        for (n = 1; n < 5; n = n + 1) begin
            axi_write(n*4, 32'hA000_0000 + n, 4'hF, 0, rs); check("wr resp", rs, 0);
        end
        for (n = 1; n < 5; n = n + 1) begin
            axi_read(n*4, rd, rs); check("readback", rd, 32'hA000_0000 + n);
        end
        check("reg_out", reg_out[3*32 +: 32], 32'hA000_0003);

        // byte strobes
        axi_write(5'h04, 32'hFFFF_FFFF, 4'b0101, 0, rs);
        axi_read (5'h04, rd, rs); check("strobe 0101", rd, 32'hA0FF_00FF);
        axi_write(5'h04, 32'h1122_3344, 4'b1000, 0, rs);
        axi_read (5'h04, rd, rs); check("strobe 1000", rd, 32'h11FF_00FF);

        // AW first, W three cycles later
        axi_write(5'h08, 32'hDEAD_BEEF, 4'hF, 3, rs);
        axi_read (5'h08, rd, rs); check("late W", rd, 32'hDEAD_BEEF);

        // write to RO register is discarded but acknowledged
        axi_write(5'h14, 32'h0BAD_0BAD, 4'hF, 0, rs); check("RO wr resp", rs, 0);
        axi_read (5'h14, rd, rs); check("RO unchanged", rd, 32'h1234_5678);

        // out of range -> SLVERR, no side-effect
        axi_write(5'h18, 32'h1, 4'hF, 0, rs); check("OOR write resp", rs, 2);
        axi_read (5'h1C, rd, rs);             check("OOR read resp", rs, 2);
        check("OOR read data", rd, 0);
        axi_read (5'h00, rd, rs); check("reg0 intact", rd, 32'hCAFE0001);

        if (errors == 0) $display("TEST PASSED (axil_regfile)");
        else             $display("TEST FAILED (%0d errors)", errors);
        $finish;
    end

    initial begin #200000; $display("TIMEOUT"); $finish; end
endmodule
