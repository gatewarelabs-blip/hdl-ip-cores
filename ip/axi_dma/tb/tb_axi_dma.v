`timescale 1ns/1ps
// DMA against an AXI4 slave memory model (64 KB, random ready/latency, protocol checkers).
// Random transfers (all alignments to the bus word, lengths 0..1500 words, crossing 4KB boundaries)
// are compared word by word with a software copy; bytes outside the destination must be untouched.
// Also: read-error and write-error regions must set `err` and must not write bad data.
module axi_slave_model #(parameter AW = 32, parameter DW = 32) (
    input  wire clk, input wire rstn,
    input  wire [AW-1:0] araddr, input wire [7:0] arlen, input wire [2:0] arsize, input wire [1:0] arburst, input wire arvalid, output reg arready,
    output reg [DW-1:0] rdata, output reg [1:0] rresp, output reg rlast, output reg rvalid, input wire rready,
    input  wire [AW-1:0] awaddr, input wire [7:0] awlen, input wire [2:0] awsize, input wire [1:0] awburst, input wire awvalid, output reg awready,
    input  wire [DW-1:0] wdata, input wire [DW/8-1:0] wstrb, input wire wlast, input wire wvalid, output reg wready,
    output reg [1:0] bresp, output reg bvalid, input wire bready,
    output reg [31:0] errs, output reg [31:0] nrbeats, output reg [31:0] nwbeats
);
    localparam BYTES = DW/8;
    reg [DW-1:0] mem [0:16383];                 // 64 KB
    integer i;
    initial begin errs = 0; nrbeats = 0; nwbeats = 0; for (i = 0; i < 16384; i = i + 1) mem[i] = 0; end

    // error windows: reads of 0xF000..0xF3FF fail, writes to 0xF800..0xFBFF fail
    function rd_bad(input [AW-1:0] a); rd_bad = (a[15:10] == 6'b111100); endfunction
    function wr_bad(input [AW-1:0] a); wr_bad = (a[15:10] == 6'b111110); endfunction

    // ---------------- read side ----------------
    reg [AW-1:0] ra; reg [8:0] rleft; reg rbusy; reg rbad;
    // ---------------- write side ----------------
    reg [AW-1:0] wa; reg wbusy; reg wbad; reg got_aw; reg [8:0] wleft;
    integer bw;

    always @(posedge clk) begin
        if (!rstn) begin
            arready <= 0; rvalid <= 0; rbusy <= 0; awready <= 0; wready <= 0; bvalid <= 0; wbusy <= 0;
        end else begin
            // ---- AR ----
            arready <= !rbusy && (($random & 3) != 0);
            if (arvalid && arready) begin
                if (arlen > 15)         begin errs = errs + 1; $display("burst too long (read) %0d", arlen + 1); end
                if (arsize !== $clog2(BYTES)) begin errs = errs + 1; $display("bad arsize"); end
                if (arburst !== 2'b01)  begin errs = errs + 1; $display("bad arburst"); end
                if (araddr[11:0] + (arlen + 1) * BYTES > 4096) begin errs = errs + 1; $display("read burst crosses 4KB: %h len %0d", araddr, arlen + 1); end
                if (araddr % BYTES) begin errs = errs + 1; $display("unaligned read addr %h", araddr); end
                ra <= araddr; rleft <= arlen + 1; rbusy <= 1; rbad <= rd_bad(araddr);
            end
            // ---- R ----
            if (rbusy && !rvalid && (($random & 3) != 0)) begin
                rvalid <= 1; rdata <= mem[ra[15:2]]; rresp <= rbad ? 2'b10 : 2'b00; rlast <= (rleft == 1);
            end
            if (rvalid && rready) begin
                rvalid <= 0; ra <= ra + BYTES; rleft <= rleft - 1; nrbeats = nrbeats + 1;
                if (rleft == 1) rbusy <= 0;
            end

            // ---- AW ----
            awready <= !wbusy && !bvalid && (($random & 3) != 0);
            if (awvalid && awready) begin
                if (awlen > 15)         begin errs = errs + 1; $display("burst too long (write) %0d", awlen + 1); end
                if (awsize !== $clog2(BYTES)) begin errs = errs + 1; $display("bad awsize"); end
                if (awburst !== 2'b01)  begin errs = errs + 1; $display("bad awburst"); end
                if (awaddr[11:0] + (awlen + 1) * BYTES > 4096) begin errs = errs + 1; $display("write burst crosses 4KB: %h len %0d", awaddr, awlen + 1); end
                if (awaddr % BYTES) begin errs = errs + 1; $display("unaligned write addr %h", awaddr); end
                wa <= awaddr; wleft <= awlen + 1; wbusy <= 1; wbad <= wr_bad(awaddr);
            end
            // ---- W ----
            wready <= wbusy && (($random & 3) != 0);
            if (wvalid && wready) begin
                if (!wbad) for (bw = 0; bw < BYTES; bw = bw + 1) if (wstrb[bw]) mem[wa[15:2]][bw*8 +: 8] <= wdata[bw*8 +: 8];
                if (wlast !== (wleft == 1)) begin errs = errs + 1; $display("wlast wrong at wleft=%0d", wleft); end
                wa <= wa + BYTES; wleft <= wleft - 1; nwbeats = nwbeats + 1;
                if (wleft == 1) begin wbusy <= 0; wready <= 0; bvalid <= 1; bresp <= wbad ? 2'b10 : 2'b00; end
            end
            if (bvalid && bready) bvalid <= 0;
        end
    end
endmodule

module tb_axi_dma;
    localparam AW = 32, DW = 32, BYTES = 4;
    reg clk = 0, rstn = 0;
    always #5 clk = ~clk;

    reg start = 0; reg [AW-1:0] src_addr = 0, dst_addr = 0; reg [15:0] len = 0;
    wire busy, done, err;
    wire [AW-1:0] araddr, awaddr; wire [7:0] arlen, awlen; wire [2:0] arsize, awsize; wire [1:0] arburst, awburst;
    wire arvalid, arready, rvalid, rready, rlast, awvalid, awready, wvalid, wready, wlast, bvalid, bready;
    wire [DW-1:0] rdata, wdata; wire [1:0] rresp, bresp; wire [3:0] wstrb;
    wire [31:0] serrs, nrb, nwb;

    axi_dma #(.AW(AW), .DW(DW), .LW(16), .MAXBEATS(16)) dut (.clk(clk), .rstn(rstn), .start(start), .src_addr(src_addr), .dst_addr(dst_addr),
        .len_words(len), .busy(busy), .done(done), .err(err),
        .araddr(araddr), .arlen(arlen), .arsize(arsize), .arburst(arburst), .arvalid(arvalid), .arready(arready),
        .rdata(rdata), .rresp(rresp), .rlast(rlast), .rvalid(rvalid), .rready(rready),
        .awaddr(awaddr), .awlen(awlen), .awsize(awsize), .awburst(awburst), .awvalid(awvalid), .awready(awready),
        .wdata(wdata), .wstrb(wstrb), .wlast(wlast), .wvalid(wvalid), .wready(wready), .bresp(bresp), .bvalid(bvalid), .bready(bready));

    axi_slave_model #(.AW(AW), .DW(DW)) mem (.clk(clk), .rstn(rstn),
        .araddr(araddr), .arlen(arlen), .arsize(arsize), .arburst(arburst), .arvalid(arvalid), .arready(arready),
        .rdata(rdata), .rresp(rresp), .rlast(rlast), .rvalid(rvalid), .rready(rready),
        .awaddr(awaddr), .awlen(awlen), .awsize(awsize), .awburst(awburst), .awvalid(awvalid), .awready(awready),
        .wdata(wdata), .wstrb(wstrb), .wlast(wlast), .wvalid(wvalid), .wready(wready), .bresp(bresp), .bvalid(bvalid), .bready(bready),
        .errs(serrs), .nrbeats(nrb), .nwbeats(nwb));

    integer errors = 0, i, t, ncopy, cycles;
    reg [31:0] ref_mem [0:16383];
    reg [31:0] s_w, d_w, l_w;

    task run(input [AW-1:0] s, input [AW-1:0] d, input [15:0] l, input expect_err);
        integer w;
        begin
            @(negedge clk); src_addr = s; dst_addr = d; len = l; start = 1; @(negedge clk); start = 0;
            cycles = 0;
            while (!done && cycles < 200000) begin @(posedge clk); cycles = cycles + 1; end
            if (cycles >= 200000) begin errors = errors + 1; $display("hang: src %h dst %h len %0d", s, d, l); end
            @(negedge clk);
            if (busy) begin errors = errors + 1; $display("busy after done"); end
            if (err !== expect_err) begin errors = errors + 1; $display("err=%b expected %b (src %h dst %h len %0d)", err, expect_err, s, d, l); end
            if (!expect_err) for (w = 0; w < l; w = w + 1) ref_mem[(d >> 2) + w] = ref_mem[(s >> 2) + w];
        end
    endtask

    task compare(input [255:0] what);
        integer w, bad;
        begin
            bad = 0;
            for (w = 0; w < 16384; w = w + 1)
                if (mem.mem[w] !== ref_mem[w]) begin bad = bad + 1; if (bad < 4) $display("%0s: word %0d (addr %h) got %h exp %h", what, w, w*4, mem.mem[w], ref_mem[w]); end
            if (bad) begin errors = errors + 1; $display("%0s: %0d mismatching words", what, bad); end
        end
    endtask

    integer sw, dw, lw, tries;
    initial begin
        repeat (5) @(posedge clk); rstn = 1; repeat (3) @(posedge clk);
        // fill source area 0x0000..0x7FFF with random data (words 0..8191), mirror in the reference
        for (i = 0; i < 16384; i = i + 1) begin
            ref_mem[i] = (i < 8192 || (i >= 12288 && i < 13312)) ? $random : 32'h0;
            mem.mem[i] = ref_mem[i];
        end
        // directed
        run(32'h0000, 32'h8000, 0, 0);                    // zero length
        run(32'h0000, 32'h8000, 1, 0);
        run(32'h0010, 32'h8040, 15, 0);
        run(32'h0020, 32'h9000, 16, 0);
        run(32'h0040, 32'hA000, 17, 0);
        run(32'h0FF0, 32'hB0F8, 100, 0);                  // both sides cross 4KB boundaries (misaligned relative to each other)
        run(32'h1004, 32'hC7FC, 1000, 0);
        compare("directed");
        // random non-overlapping copies: source words 0..8191, destination words 8192..16383 minus the error windows
        for (t = 0; t < 40; t = t + 1) begin
            lw = {$random} % 1500;
            sw = {$random} % (8192 - 1500);
            dw = 8192 + ({$random} % (3000 - 0));              // dst 0x8000..0xAEFF, stays below the 0xF000 error windows
            run(sw*4, dw*4, lw, 0);
        end
        compare("random");
        // read-error region (0xF000..0xF3FF): err must be set, destination untouched
        run(32'hF000, 32'h8000, 8, 1);
        run(32'hEFF0, 32'h8100, 20, 1);                   // crosses into the bad region in the second chunk
        for (i = 0; i < 4; i = i + 1) ref_mem[(32'h8100 >> 2) + i] = ref_mem[(32'hEFF0 >> 2) + i];   // first chunk (4 words) was copied before the failure
        compare("read err");
        // write-error region (0xF800..0xFBFF)
        run(32'h0000, 32'hF800, 8, 1);
        // err clears on the next transfer
        run(32'h0000, 32'h8000, 4, 0);
        compare("after err");

        if (errors == 0 && serrs == 0) $display("TEST PASSED (axi_dma: %0d read beats, %0d write beats)", nrb, nwb);
        else $display("TEST FAILED (tb errors %0d, slave errors %0d)", errors, serrs);
        $finish;
    end
    initial begin #400000000; $display("TIMEOUT"); $finish; end
endmodule
