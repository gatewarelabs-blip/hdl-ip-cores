`timescale 1ns/1ps
module tb_async_fifo;
    localparam DW = 16, AW = 3, N = 3000;
    reg wclk = 0, rclk = 0, wrst = 1, rrst = 1;
    always #5    wclk = ~wclk;     // 100 MHz
    always #6.5  rclk = ~rclk;     // ~77 MHz, unrelated phase

    reg          wr_en = 0, rd_en = 0;
    reg  [DW-1:0] wdata = 0;
    wire         wfull, rvalid, rempty;
    wire [DW-1:0] rdata;

    async_fifo #(.DW(DW), .AW(AW)) dut (
        .wclk(wclk), .wrst(wrst), .wr_en(wr_en), .wdata(wdata), .wfull(wfull),
        .rclk(rclk), .rrst(rrst), .rd_en(rd_en), .rdata(rdata),
        .rvalid(rvalid), .rempty(rempty));

    integer wcnt = 0, rcnt = 0, errors = 0;
    reg seen_full = 0, seen_empty = 0;
    integer wprob = 70, rprob = 70, phase = 0;

    // count accepted writes using pre-edge values
    always @(posedge wclk) if (!wrst && wr_en && !wfull) wcnt = wcnt + 1;

    // writer (write domain): data derived from wcnt, so a refused word is retried
    always @(negedge wclk) if (!wrst) begin
        wr_en = 0;
        if (wcnt < N && ((($random & 255) * 100) / 256) < wprob) begin
            wr_en = 1; wdata = wcnt[DW-1:0] ^ 16'hA5A5;
        end
        if (wfull) seen_full = 1;
    end
    // reader (read domain)
    always @(negedge rclk) if (!rrst) begin
        if (rvalid) begin
            if (rdata !== ((rcnt[DW-1:0]) ^ 16'hA5A5)) begin
                errors = errors + 1;
                $display("mismatch idx %0d got %h exp %h", rcnt, rdata, rcnt[DW-1:0] ^ 16'hA5A5);
            end
            rcnt = rcnt + 1;
        end
        rd_en = ((($random & 255) * 100) / 256) < rprob;
        if (rempty) seen_empty = 1;
    end

    // change traffic mix to hit full and empty
    always @(posedge wclk) begin
        phase = (wcnt / 300) % 3;
        case (phase)
            0: begin wprob = 90; rprob = 20; end
            1: begin wprob = 20; rprob = 90; end
            default: begin wprob = 60; rprob = 60; end
        endcase
    end

    initial begin
        repeat (6) @(posedge wclk);
        repeat (6) @(posedge rclk);
        wrst = 0; rrst = 0;
        fork : wait_done
            begin wait (rcnt == N); disable wait_done; end
            begin #4000000; $display("TIMEOUT wcnt=%0d rcnt=%0d", wcnt, rcnt); errors = errors + 1; disable wait_done; end
        join
        repeat (10) @(posedge rclk);
        if (!seen_full || !seen_empty) begin errors = errors + 1; $display("flags never exercised"); end
        if (errors == 0) $display("TEST PASSED (async_fifo, %0d words)", rcnt);
        else             $display("TEST FAILED (%0d errors)", errors);
        $finish;
    end
endmodule
