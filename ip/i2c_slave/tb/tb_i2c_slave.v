`timescale 1ns/1ps
// i2c_master <-> i2c_slave on a wired-AND bus. The slave user port is a 256-byte
// memory with pointer (first written byte = pointer, auto-increment). Checks:
// write / read back, repeated start, wrong address (NACK, no activity), master
// NACK on last read byte, clock stretching by the slave (late tx data), several
// SCL speeds, run-time address change, addr_match / stop counts.
module tb_i2c_slave;
    reg clk = 0, rst = 1;
    always #5 clk = ~clk;

    reg        cmd_valid = 0, cmd_start = 0, cmd_write = 0, cmd_read = 0, cmd_stop = 0, cmd_nack = 0;
    reg  [7:0] cmd_data = 0;
    wire       cmd_ready, rsp_valid, rsp_nack, m_scl_low, m_sda_low, s_scl_low, s_sda_low;
    wire [7:0] rsp_data;
    wire sda = ~(m_sda_low | s_sda_low);
    wire scl = ~(m_scl_low | s_scl_low);

    reg [15:0] prescale = 6;
    reg [6:0]  addr = 7'h50;
    i2c_master mst (
        .clk(clk), .rst(rst), .cfg_prescale(prescale),
        .cmd_valid(cmd_valid), .cmd_ready(cmd_ready), .cmd_start(cmd_start),
        .cmd_write(cmd_write), .cmd_read(cmd_read), .cmd_stop(cmd_stop),
        .cmd_nack(cmd_nack), .cmd_data(cmd_data),
        .rsp_valid(rsp_valid), .rsp_data(rsp_data), .rsp_nack(rsp_nack),
        .scl_i(scl), .sda_i(sda), .scl_low(m_scl_low), .sda_low(m_sda_low));

    wire addr_match, rd_n_wr, rx_valid, tx_taken, stop_p;
    wire [7:0] rx_data;
    reg        tx_valid = 0;
    reg  [7:0] tx_data = 0;
    i2c_slave slv (
        .clk(clk), .rst(rst), .cfg_addr(addr),
        .scl_i(scl), .sda_i(sda), .scl_low(s_scl_low), .sda_low(s_sda_low),
        .addr_match(addr_match), .rd_n_wr(rd_n_wr), .rx_valid(rx_valid), .rx_data(rx_data),
        .tx_valid(tx_valid), .tx_data(tx_data), .tx_taken(tx_taken), .stop(stop_p));

    // ---- slave-side memory model ----
    reg [7:0] mem [0:255];
    reg [7:0] ptr = 0;
    reg       got_ptr = 0, rd_mode = 0;
    integer   late = 0;                    // clocks to wait before offering read data (forces stretching)
    integer   wait_cnt = 0, n_match = 0, n_stop = 0, n_rx = 0, n_tx = 0;
    integer   i;
    initial for (i = 0; i < 256; i = i + 1) mem[i] = 8'h00;

    always @(posedge clk) begin
        if (addr_match) begin n_match = n_match + 1; got_ptr = 0; rd_mode = rd_n_wr; wait_cnt = 0; tx_valid <= 1'b0; end
        if (rx_valid) begin
            n_rx = n_rx + 1;
            if (!got_ptr) begin ptr = rx_data; got_ptr = 1; end
            else begin mem[ptr] = rx_data; ptr = ptr + 1; end
        end
        if (stop_p) begin n_stop = n_stop + 1; rd_mode = 0; tx_valid <= 1'b0; end
        if (tx_taken) begin n_tx = n_tx + 1; ptr = ptr + 1; tx_valid <= 1'b0; wait_cnt = 0; end
        if (rd_mode && !tx_valid && !tx_taken) begin
            wait_cnt = wait_cnt + 1;
            if (wait_cnt > late) begin tx_data <= mem[ptr]; tx_valid <= 1'b1; end
        end
    end

    // ---- master command tasks (same style as tb_i2c_master) ----
    integer errors = 0;
    reg [7:0] got; reg got_nack;
    task cmd(input s, input w, input r, input p, input nk, input [7:0] d);
        begin
            @(negedge clk);
            while (!cmd_ready) @(negedge clk);
            cmd_valid = 1; cmd_start = s; cmd_write = w; cmd_read = r; cmd_stop = p; cmd_nack = nk; cmd_data = d;
            @(negedge clk); cmd_valid = 0;
            @(posedge rsp_valid);
            #1 got = rsp_data; got_nack = rsp_nack;
        end
    endtask

    task wr3(input [6:0] a, input [7:0] p0, input [7:0] b0, input [7:0] b1);
        begin
            cmd(1, 1, 0, 0, 0, {a, 1'b0});
            if (a == addr && got_nack) begin errors = errors + 1; $display("addr NACK"); end
            if (a != addr && !got_nack) begin errors = errors + 1; $display("missing NACK"); end
            if (a == addr) begin
                cmd(0, 1, 0, 0, 0, p0); if (got_nack) begin errors = errors + 1; $display("ptr NACK"); end
                cmd(0, 1, 0, 0, 0, b0); if (got_nack) begin errors = errors + 1; $display("b0 NACK"); end
                cmd(0, 1, 0, 1, 0, b1); if (got_nack) begin errors = errors + 1; $display("b1 NACK"); end
            end else cmd(0, 0, 0, 1, 0, 0);
        end
    endtask

    task rd3(input [7:0] p0, input [7:0] e0, input [7:0] e1, input [7:0] e2);
        begin
            cmd(1, 1, 0, 0, 0, {addr, 1'b0}); cmd(0, 1, 0, 0, 0, p0);      // set pointer
            cmd(1, 1, 0, 0, 0, {addr, 1'b1});                             // repeated START, read
            if (got_nack) begin errors = errors + 1; $display("read addr NACK"); end
            cmd(0, 0, 1, 0, 0, 0); if (got !== e0) begin errors = errors + 1; $display("rd0 %h exp %h", got, e0); end
            cmd(0, 0, 1, 0, 0, 0); if (got !== e1) begin errors = errors + 1; $display("rd1 %h exp %h", got, e1); end
            cmd(0, 0, 1, 1, 1, 0); if (got !== e2) begin errors = errors + 1; $display("rd2 %h exp %h", got, e2); end
        end
    endtask

    integer m0, s0, k;
    initial begin
        repeat (6) @(negedge clk); rst = 0; repeat (6) @(negedge clk);

        wr3(7'h50, 8'h10, 8'hA5, 8'h5A);
        if (mem[8'h10] !== 8'hA5 || mem[8'h11] !== 8'h5A) begin errors = errors + 1; $display("write wrong %h %h", mem[8'h10], mem[8'h11]); end
        mem[8'h12] = 8'hC3;
        rd3(8'h10, 8'hA5, 8'h5A, 8'hC3);

        m0 = n_match;
        wr3(7'h51, 8'h00, 8'h77, 8'h88);                     // other address: nobody answers
        if (n_match != m0 || mem[0] !== 8'h00) begin errors = errors + 1; $display("slave reacted to a foreign address"); end

        // slave stretches SCL: read data offered 300 clocks late
        late = 300;
        mem[8'h20] = 8'h81; mem[8'h21] = 8'h18; mem[8'h22] = 8'hE7;
        rd3(8'h20, 8'h81, 8'h18, 8'hE7);
        late = 0;

        // speeds
        prescale = 4;
        wr3(7'h50, 8'h30, 8'h3C, 8'hC3); rd3(8'h30, 8'h3C, 8'hC3, 8'h00);
        prescale = 20;
        wr3(7'h50, 8'h40, 8'hF0, 8'h0F); rd3(8'h40, 8'hF0, 8'h0F, 8'h00);
        prescale = 6;

        // run-time address change
        addr = 7'h2A;
        wr3(7'h2A, 8'h50, 8'h12, 8'h34); rd3(8'h50, 8'h12, 8'h34, 8'h00);
        s0 = n_match; wr3(7'h50, 8'h60, 8'hDD, 8'hEE);       // old address is now foreign
        if (n_match != s0 || mem[8'h60] === 8'hDD) begin errors = errors + 1; $display("old address still answered"); end

        // many random byte reads, back-to-back
        addr = 7'h50;
        for (k = 0; k < 16; k = k + 1) mem[8'h80 + k] = (k * 37 + 11);
        cmd(1, 1, 0, 0, 0, {addr, 1'b0}); cmd(0, 1, 0, 0, 0, 8'h80);
        cmd(1, 1, 0, 0, 0, {addr, 1'b1});
        for (k = 0; k < 16; k = k + 1) begin
            cmd(0, 0, 1, (k == 15), (k == 15), 0);
            if (got !== ((k * 37 + 11) & 8'hFF)) begin errors = errors + 1; $display("burst rd %0d got %h", k, got); end
        end
        repeat (40) @(posedge clk);

        if (n_stop < 9) begin errors = errors + 1; $display("stop pulses %0d", n_stop); end
        if (!(scl === 1'b1 && sda === 1'b1)) begin errors = errors + 1; $display("bus not idle at end"); end
        if (errors == 0) $display("TEST PASSED (i2c_slave: write/read, repeated start, NACK, stretching, speeds, address change, burst read)");
        else             $display("TEST FAILED (%0d errors)", errors);
        $finish;
    end
    initial begin #200000000; $display("TIMEOUT"); $finish; end
endmodule
