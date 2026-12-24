`timescale 1ns/1ps
module tb_i2c_master;
    reg clk = 0, rst = 1;
    always #5 clk = ~clk;

    reg        cmd_valid = 0, cmd_start = 0, cmd_write = 0, cmd_read = 0, cmd_stop = 0, cmd_nack = 0;
    reg  [7:0] cmd_data = 0;
    wire       cmd_ready, rsp_valid, rsp_nack, scl_low, sda_low;
    wire [7:0] rsp_data;

    // open-drain bus with two drivers (master + slave model), pulled up
    reg  s_sda_l = 0, s_scl_l = 0;
    wire sda = ~(sda_low | s_sda_l);
    wire scl = ~(scl_low | s_scl_l);

    reg [15:0] prescale = 6;
    i2c_master dut (
        .clk(clk), .rst(rst), .cfg_prescale(prescale),
        .cmd_valid(cmd_valid), .cmd_ready(cmd_ready), .cmd_start(cmd_start),
        .cmd_write(cmd_write), .cmd_read(cmd_read), .cmd_stop(cmd_stop),
        .cmd_nack(cmd_nack), .cmd_data(cmd_data),
        .rsp_valid(rsp_valid), .rsp_data(rsp_data), .rsp_nack(rsp_nack),
        .scl_i(scl), .sda_i(sda), .scl_low(scl_low), .sda_low(sda_low));

    // ------------------------------------------------------------------
    // behavioural slave, 7-bit address 0x50, 256-byte memory, auto-increment
    // ------------------------------------------------------------------
    reg [7:0] mem [0:255];
    reg [7:0] ptr = 0, shreg = 0, txb = 0;
    reg [3:0] bcnt = 0;
    reg [1:0] sst = 0;                 // 0 idle, 1 addr, 2 wdata, 3 rdata
    reg       rw = 0, match = 0, rd_nack = 0;
    reg       stretch_en = 0;
    integer   i;
    initial for (i = 0; i < 256; i = i + 1) mem[i] = 8'h00;

    always @(negedge sda) if (scl === 1'b1) begin sst = 1; bcnt = 0; ptr = 0; rd_nack = 0; end   // START
    always @(posedge sda) if (scl === 1'b1) begin sst = 0; s_sda_l = 0; end                       // STOP

    always @(posedge scl) if (sst != 0) begin
        if (bcnt < 8) begin
            if (sst != 3) shreg = {shreg[6:0], sda};
            bcnt = bcnt + 1;
            if (bcnt == 8) begin
                if (sst == 1) begin rw = shreg[0]; match = (shreg[7:1] == 7'h50); end
                if (sst == 2) begin mem[ptr] = shreg; ptr = ptr + 1; end
            end
        end else if (bcnt == 8) begin
            bcnt = 9;                                     // ACK bit sampled
            if (sst == 3 && sda) rd_nack = 1;
        end
    end

    always @(negedge scl) if (sst != 0) begin
        if (bcnt == 9) begin
            bcnt = 0; s_sda_l = 0;
            if (sst == 1)      sst = match ? (rw ? 3 : 2) : 0;
            else if (sst == 3 && rd_nack) sst = 0;
            if (sst == 3) begin txb = mem[ptr]; ptr = ptr + 1; end
        end else if (bcnt == 8) begin
            s_sda_l = (sst == 1) ? match : (sst == 2) ? 1'b1 : 1'b0;   // ACK
        end
        if (sst == 3 && bcnt < 8) s_sda_l = ~txb[7 - bcnt];
    end

    // clock stretching: hold SCL low for 200 ns after the falling edge of
    // every 8th bit when enabled
    always @(negedge scl) if (stretch_en && sst != 0 && bcnt == 7) begin
        s_scl_l = 1; #200; s_scl_l = 0;
    end

    // ------------------------------------------------------------------
    // test tasks
    // ------------------------------------------------------------------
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

    task write_bytes(input [7:0] addr_rw, input [7:0] b0, input [7:0] b1, input [7:0] b2);
        begin
            cmd(1, 1, 0, 0, 0, addr_rw);
            if (addr_rw[7:1] == 7'h50 && got_nack) begin errors = errors + 1; $display("addr NACK"); end
            if (addr_rw[7:1] != 7'h50 && !got_nack) begin errors = errors + 1; $display("missing NACK"); end
            if (addr_rw[7:1] == 7'h50) begin
                cmd(0, 1, 0, 0, 0, b0); if (got_nack) begin errors = errors + 1; $display("b0 NACK"); end
                cmd(0, 1, 0, 0, 0, b1); if (got_nack) begin errors = errors + 1; $display("b1 NACK"); end
                cmd(0, 1, 0, 1, 0, b2); if (got_nack) begin errors = errors + 1; $display("b2 NACK"); end
            end else cmd(0, 0, 0, 1, 0, 0);          // lone STOP
        end
    endtask

    task read_check(input [7:0] e0, input [7:0] e1, input [7:0] e2);
        begin
            cmd(1, 1, 0, 0, 0, 8'hA1);
            if (got_nack) begin errors = errors + 1; $display("read addr NACK"); end
            cmd(0, 0, 1, 0, 0, 0); if (got !== e0) begin errors = errors + 1; $display("rd0 %h exp %h", got, e0); end
            cmd(0, 0, 1, 0, 0, 0); if (got !== e1) begin errors = errors + 1; $display("rd1 %h exp %h", got, e1); end
            cmd(0, 0, 1, 1, 1, 0); if (got !== e2) begin errors = errors + 1; $display("rd2 %h exp %h", got, e2); end
        end
    endtask

    initial begin
        repeat (6) @(negedge clk); rst = 0; repeat (4) @(negedge clk);

        write_bytes(8'hA0, 8'h3C, 8'hC3, 8'h5A);        // write 3 bytes
        read_check(8'h3C, 8'hC3, 8'h5A);                // read them back
        if (mem[0] !== 8'h3C || mem[2] !== 8'h5A) begin errors = errors + 1; $display("slave memory wrong"); end

        write_bytes(8'hA4, 8'h00, 8'h00, 8'h00);        // wrong address -> NACK

        // repeated start: write pointer-less then read in one transaction
        cmd(1, 1, 0, 0, 0, 8'hA1); cmd(0, 0, 1, 1, 1, 0);
        if (got !== 8'h3C) begin errors = errors + 1; $display("repeated-start read %h", got); end

        // with clock stretching
        stretch_en = 1;
        write_bytes(8'hA0, 8'h11, 8'h22, 8'h33);
        read_check(8'h11, 8'h22, 8'h33);
        stretch_en = 0;

        // run-time speed change: faster (prescale 4) and slower (prescale 20)
        prescale = 4;
        write_bytes(8'hA0, 8'h5A, 8'hA5, 8'h0F);
        read_check(8'h5A, 8'hA5, 8'h0F);
        prescale = 20;
        write_bytes(8'hA0, 8'h81, 8'h18, 8'hE7);
        read_check(8'h81, 8'h18, 8'hE7);

        if (!(scl === 1'b1 && sda === 1'b1)) begin errors = errors + 1; $display("bus not idle at end"); end
        if (errors == 0) $display("TEST PASSED (i2c_master)");
        else             $display("TEST FAILED (%0d errors)", errors);
        $finish;
    end
    initial begin #60000000; $display("TIMEOUT"); $finish; end
endmodule
