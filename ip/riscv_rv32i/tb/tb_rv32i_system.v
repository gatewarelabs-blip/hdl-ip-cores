`timescale 1ns/1ps
// CPU + RAM + the gpio core: the program of the user guide toggles the LEDs.
module tb_rv32i_system;
    reg aclk = 0, aresetn = 0;
    always #5 aclk = ~aclk;

    wire [31:0] awaddr, wdata, araddr, rdata;
    wire [3:0]  wstrb, halt_cause;
    wire [1:0]  bresp, rresp;
    wire        awvalid, awready, wvalid, wready, bvalid, bready, arvalid, arready, rvalid, rready;
    wire        halted, retire_valid, irq;
    wire [31:0] retire_pc, retire_data;
    wire [4:0]  retire_rd;
    wire [15:0] led, oe;

    rv32i_system #(.AW(10)) dut (
        .aclk(aclk), .aresetn(aresetn),
        .p_awaddr(awaddr), .p_awvalid(awvalid), .p_awready(awready), .p_wdata(wdata), .p_wstrb(wstrb),
        .p_wvalid(wvalid), .p_wready(wready), .p_bresp(bresp), .p_bvalid(bvalid), .p_bready(bready),
        .p_araddr(araddr), .p_arvalid(arvalid), .p_arready(arready), .p_rdata(rdata), .p_rresp(rresp),
        .p_rvalid(rvalid), .p_rready(rready),
        .halted(halted), .halt_cause(halt_cause), .retire_valid(retire_valid), .retire_pc(retire_pc),
        .retire_rd(retire_rd), .retire_data(retire_data));

    gpio #(.WIDTH(16)) u_gpio (
        .aclk(aclk), .aresetn(aresetn),
        .awaddr(awaddr[7:0]), .awvalid(awvalid), .awready(awready), .wdata(wdata), .wstrb(wstrb),
        .wvalid(wvalid), .wready(wready), .bresp(bresp), .bvalid(bvalid), .bready(bready),
        .araddr(araddr[7:0]), .arvalid(arvalid), .arready(arready), .rdata(rdata), .rresp(rresp),
        .rvalid(rvalid), .rready(rready), .gpio_in(led), .gpio_out(led), .gpio_oe(oe), .irq(irq));

    integer errors = 0, changes = 0, k, cycles = 0;
    reg [15:0] last = 0;
    always @(negedge aclk) if (aresetn) begin
        cycles = cycles + 1;
        if (led !== last) begin
            changes = changes + 1;
            if (led !== (changes[0] ? 16'h0001 : 16'h0000)) errors = errors + 1;
            last = led;
        end
    end

    initial begin
        #1;
        // lui x1,0x80000 ; li x2,0xFFFF ; sw x2,4(x1) ; li x3,1
        // loop: sw x3,32(x1) ; li x4,20 ; delay: addi x4,x4,-1 ; bne x4,x0,delay ; lw x5,8(x1) ; jal loop
        dut.u_ram.mem[0] = 32'h800000b7;
        dut.u_ram.mem[1] = 32'h00010137;
        dut.u_ram.mem[2] = 32'hfff10113;
        dut.u_ram.mem[3] = 32'h0020a223;
        dut.u_ram.mem[4] = 32'h00100193;
        dut.u_ram.mem[5] = 32'h0230a023;
        dut.u_ram.mem[6] = 32'h01400213;
        dut.u_ram.mem[7] = 32'hfff20213;
        dut.u_ram.mem[8] = 32'hfe021ee3;
        dut.u_ram.mem[9] = 32'h0080a283;
        dut.u_ram.mem[10] = 32'hfedff06f;
        repeat (4) @(negedge aclk); aresetn = 1;
        repeat (6000) @(negedge aclk);
        if (oe !== 16'hFFFF) begin errors = errors + 1; $display("direction not set"); end
        if (changes < 10)    begin errors = errors + 1; $display("LED toggled only %0d times", changes); end
        if (halted)          begin errors = errors + 1; $display("halted, cause %0d", halt_cause); end
        if (errors == 0) $display("TEST PASSED (rv32i_system + gpio, %0d LED changes)", changes);
        else             $display("TEST FAILED (%0d errors)", errors);
        $finish;
    end
    initial begin #200000; $display("TIMEOUT"); $finish; end
endmodule
