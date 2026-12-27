`timescale 1ns/1ps
// Runs every program of rv32i_vectors on the core and compares each retired
// instruction (PC, register, value), the final data memory and the stop cause
// with the Python reference model. The bus model answers after random delays
// (odd programs) or at once (even programs).
module tb_riscv_rv32i;
    reg aclk = 0, aresetn = 0;
    always #5 aclk = ~aclk;

    rv32i_vectors vec ();

    wire [31:0] awaddr, wdata, araddr;
    wire [3:0]  wstrb, halt_cause;
    wire        awvalid, wvalid, bready, arvalid, rready, halted, retire_valid;
    wire [31:0] retire_pc, retire_data, halt_pc, halt_value;
    wire [4:0]  retire_rd;
    reg         awready = 0, wready = 0, bvalid = 0, arready = 0, rvalid = 0;
    reg  [31:0] rdata = 0;
    reg  [1:0]  rresp = 0, bresp = 0;     // SLVERR for addresses with bit 30 set

    riscv_rv32i dut (
        .aclk(aclk), .aresetn(aresetn),
        .awaddr(awaddr), .awvalid(awvalid), .awready(awready), .wdata(wdata), .wstrb(wstrb),
        .wvalid(wvalid), .wready(wready), .bresp(bresp), .bvalid(bvalid), .bready(bready),
        .araddr(araddr), .arvalid(arvalid), .arready(arready), .rdata(rdata), .rresp(rresp),
        .rvalid(rvalid), .rready(rready), .halted(halted), .halt_cause(halt_cause),
        .halt_pc(halt_pc), .halt_value(halt_value),
        .retire_valid(retire_valid), .retire_pc(retire_pc), .retire_rd(retire_rd), .retire_data(retire_data));

    // ---- memory with an AXI4-Lite slave front end ----
    reg [31:0] mem [0:16383];
    reg        slow = 0;
    reg        r_pend = 0, got_aw = 0, got_w = 0;
    reg [31:0] r_addr, w_addr, w_data;
    reg [3:0]  w_strb;
    integer    i;
    function rnd(input dummy);
        rnd = !slow || ($urandom % 3 == 0);
    endfunction

    always @(negedge aclk) begin
        arready = !r_pend && !rvalid && rnd(0);
        awready = !got_aw && !bvalid && rnd(0);
        wready  = !got_w  && !bvalid && rnd(0);
    end

    reg r_go, b_go;
    always @(negedge aclk) begin r_go = rnd(0); b_go = rnd(0); end

    always @(posedge aclk) begin
        if (!aresetn) begin
            r_pend <= 0; rvalid <= 0; got_aw <= 0; got_w <= 0; bvalid <= 0;
        end else begin
            if (arvalid && arready) begin r_pend <= 1; r_addr <= araddr; end
            if (!slow && arvalid && arready) begin rvalid <= 1; rdata <= mem[araddr[15:2]]; rresp <= {araddr[30], 1'b0}; r_pend <= 0; end
            else if (r_pend && r_go)         begin rvalid <= 1; rdata <= mem[r_addr[15:2]]; rresp <= {r_addr[30], 1'b0}; r_pend <= 0; end
            else if (rvalid && rready) rvalid <= 0;

            if (awvalid && awready) begin got_aw <= 1; w_addr <= awaddr; end
            if (wvalid && wready)   begin got_w <= 1; w_data <= wdata; w_strb <= wstrb; end
            if (got_aw && got_w && b_go && !bvalid) begin
                for (i = 0; i < 4; i = i + 1)
                    if (w_strb[i] && !w_addr[30]) mem[w_addr[15:2]][i*8 +: 8] <= w_data[i*8 +: 8];
                bresp <= {w_addr[30], 1'b0};
                bvalid <= 1; got_aw <= 0; got_w <= 0;
            end else if (bvalid && bready) bvalid <= 0;
        end
    end

    // ---- checking ----
    integer errors = 0, checks = 0, p, t, k, cycles, total_cycles = 0, total_instr = 0, fast_cycles = 0, fast_instr = 0;
    reg [71:0] e;

    always @(negedge aclk) if (aresetn && retire_valid) begin
        checks = checks + 1;
        if (t >= vec.t_len[p]) begin
            errors = errors + 1;
        end else begin
            e = vec.trace[vec.t_off[p] + t];
            if ({retire_pc, 3'b000, retire_rd, retire_data} !== e) begin
                errors = errors + 1;
                if (errors < 10) $display("prog %0d instr %0d: pc %h rd %0d data %h, expected pc %h rd %0d data %h",
                    p, t, retire_pc, retire_rd, retire_data, e[71:40], e[36:32], e[31:0]);
            end
        end
        t = t + 1;
    end

    initial begin
        #1;
        for (p = 0; p < vec.NPROG; p = p + 1) begin
            @(negedge aclk); aresetn = 0; slow = p[0];
            for (k = 0; k < 16384; k = k + 1) mem[k] = 0;
            for (k = 0; k < vec.c_len[p]; k = k + 1) mem[k] = vec.code[vec.c_off[p] + k];
            t = 0;
            repeat (3) @(negedge aclk); aresetn = 1; cycles = 0;
            while (!halted && cycles < 2000000) begin @(negedge aclk); cycles = cycles + 1; end
            repeat (4) @(negedge aclk);
            if (!halted)                       begin errors = errors + 1; $display("prog %0d did not stop", p); end
            if (halt_cause !== vec.cause[p])   begin errors = errors + 1; $display("prog %0d cause %0d expected %0d", p, halt_cause, vec.cause[p]); end
            if (halt_pc !== vec.stop_pc[p])    begin errors = errors + 1; $display("prog %0d halt_pc %h expected %h", p, halt_pc, vec.stop_pc[p]); end
            if (halt_value !== vec.stop_val[p]) begin errors = errors + 1; $display("prog %0d halt_value %h expected %h", p, halt_value, vec.stop_val[p]); end
            if (t !== vec.t_len[p])            begin errors = errors + 1; $display("prog %0d retired %0d expected %0d", p, t, vec.t_len[p]); end
            for (k = 0; k < vec.DWORDS; k = k + 1) begin
                checks = checks + 1;
                if (mem[8192 + k] !== vec.data[vec.d_off[p] + k]) begin
                    errors = errors + 1;
                    if (errors < 10) $display("prog %0d mem[%h] = %h expected %h", p, 32'h8000 + 4*k, mem[8192+k], vec.data[vec.d_off[p] + k]);
                end
            end
            total_instr = total_instr + t; total_cycles = total_cycles + cycles;
            if (!slow) begin fast_instr = fast_instr + t; fast_cycles = fast_cycles + cycles; end
        end
        $display("instructions %0d; with one-clock memory: %0d clocks / %0d instructions", total_instr, fast_cycles, fast_instr);
        if (errors == 0) $display("TEST PASSED (riscv_rv32i, %0d programs, %0d instructions, %0d checks)", vec.NPROG, total_instr, checks);
        else             $display("TEST FAILED (%0d errors)", errors);
        $finish;
    end

    initial begin #60000000; $display("TIMEOUT"); $finish; end
endmodule
