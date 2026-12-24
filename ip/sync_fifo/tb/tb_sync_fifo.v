`timescale 1ns/1ps
module tb_sync_fifo;
    localparam DW = 8, AW = 3;
    reg clk = 0, rst = 1;
    always #5 clk = ~clk;

    reg          wr_en = 0, rd_en = 0;
    reg [DW-1:0] din = 0;
    wire         full, empty, dout_valid;
    wire [DW-1:0] dout;
    wire [AW:0]  level;
    reg  [AW:0]  limit = (1<<AW), pf = 6, pe = 2;
    wire prog_full, prog_empty;

    sync_fifo #(.DW(DW), .AW(AW)) dut (
        .clk(clk), .rst(rst), .wr_en(wr_en), .din(din), .full(full),
        .rd_en(rd_en), .dout(dout), .dout_valid(dout_valid), .empty(empty),
        .level(level), .cfg_limit(limit), .cfg_pf(pf), .cfg_pe(pe), .prog_full(prog_full), .prog_empty(prog_empty));

    reg [DW-1:0] model [0:1023];
    integer wp = 0, rp = 0, cp = 0, errors = 0, cyc = 0;
    reg seen_full = 0, seen_empty = 0;
    integer wprob = 50, rprob = 50;
    reg drain = 0;

    // monitor: samples pre-edge values
    always @(posedge clk) if (!rst) begin
        if (level !== (wp - rp)) begin
            errors = errors + 1; $display("level mismatch %0d vs %0d", level, wp - rp);
        end
        if (full)  seen_full  = 1;
        if (empty) seen_empty = 1;
        if (full  !== ((wp - rp) >= limit)) begin errors = errors + 1; $display("full flag wrong"); end
        if (prog_full  !== ((wp - rp) >= pf)) begin errors = errors + 1; $display("prog_full wrong"); end
        if (prog_empty !== ((wp - rp) <= pe)) begin errors = errors + 1; $display("prog_empty wrong"); end
        if (empty !== ((wp - rp) == 0))       begin errors = errors + 1; $display("empty flag wrong"); end
        if (dout_valid) begin
            if (dout !== model[cp % 1024]) begin
                errors = errors + 1;
                $display("data mismatch got %h exp %h", dout, model[cp % 1024]);
            end
            cp = cp + 1;
        end
        if (wr_en && !full)  begin model[wp % 1024] = din; wp = wp + 1; end
        if (rd_en && !empty) rp = rp + 1;
    end

    // stimulus on negedge
    always @(negedge clk) if (!rst && !drain) begin
        cyc = cyc + 1;
        if ((cyc / 200) % 3 == 0)      begin wprob = 90; rprob = 20; end
        else if ((cyc / 200) % 3 == 1) begin wprob = 20; rprob = 90; end
        else                           begin wprob = 50; rprob = 50; end
        wr_en = (($random & 255) * 100 / 256) < wprob;
        rd_en = (($random & 255) * 100 / 256) < rprob;
        din   = $random;
    end

    initial begin
        repeat (4) @(negedge clk);
        rst = 0;
        repeat (10000) @(negedge clk);
        // reconfigure at run time: smaller usable depth and thresholds (when drained)
        drain = 1; wr_en = 0; rd_en = 1; while (!empty) @(negedge clk); repeat (3) @(negedge clk);
        limit = 5; pf = 3; pe = 1; drain = 0;
        repeat (10000) @(negedge clk);
        // drain
        @(negedge clk); drain = 1; wr_en = 0; rd_en = 1;
        while (!empty) @(negedge clk);
        repeat (4) @(negedge clk);
        if (cp !== wp)  begin errors = errors + 1; $display("count mismatch wr=%0d chk=%0d", wp, cp); end
        if (!seen_full || !seen_empty) begin errors = errors + 1; $display("flags never exercised"); end
        if (errors == 0) $display("TEST PASSED (sync_fifo, %0d words)", wp);
        else             $display("TEST FAILED (%0d errors)", errors);
        $finish;
    end
endmodule
