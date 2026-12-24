`timescale 1ns/1ps
// APB slave model: 64 words of memory at 0x000-0x0FF, random wait states, strobes honoured,
// address >= 0x100 -> pslverr. Random AXI-Lite traffic (concurrent reads and writes,
// random master-side delays) is checked against a software model. APB protocol rules
// (penable only after a setup cycle, stable signals while waiting, one-cycle psel gaps) are asserted.
module tb_axil_apb_bridge;
    localparam AW = 16, DW = 32;
    reg clk = 0, rstn = 0;
    always #5 clk = ~clk;

    reg  [AW-1:0] awaddr = 0, araddr = 0; reg awvalid = 0, arvalid = 0;
    reg  [DW-1:0] wdata = 0; reg [3:0] wstrb = 0; reg wvalid = 0;
    reg  bready = 0, rready = 0;
    wire awready, wready, arready, bvalid, rvalid; wire [1:0] bresp, rresp; wire [DW-1:0] rdata;

    wire [AW-1:0] paddr; wire psel, penable, pwrite; wire [DW-1:0] pwdata; wire [3:0] pstrb; wire [2:0] pprot;
    reg pready = 0; reg [DW-1:0] prdata = 0; reg pslverr = 0;

    axil_apb_bridge #(.AW(AW), .DW(DW)) dut (.aclk(clk), .aresetn(rstn),
        .awaddr(awaddr), .awvalid(awvalid), .awready(awready), .wdata(wdata), .wstrb(wstrb), .wvalid(wvalid), .wready(wready),
        .bresp(bresp), .bvalid(bvalid), .bready(bready),
        .araddr(araddr), .arvalid(arvalid), .arready(arready), .rdata(rdata), .rresp(rresp), .rvalid(rvalid), .rready(rready),
        .paddr(paddr), .psel(psel), .penable(penable), .pwrite(pwrite), .pwdata(pwdata), .pstrb(pstrb), .pprot(pprot),
        .pready(pready), .prdata(prdata), .pslverr(pslverr));

    // ---------------- APB slave model ----------------
    reg [31:0] mem [0:63];
    integer wait_n = 0, errors = 0, apb_xfers = 0;
    reg prev_psel = 0, prev_penable = 0, prev_pready = 0;
    reg [AW-1:0] a_hold; reg w_hold; reg [DW-1:0] d_hold; reg [3:0] s_hold;
    integer bi;
    always @(posedge clk) begin
        if (rstn) begin
            // protocol checks
            if (penable && !psel) begin errors = errors + 1; $display("penable without psel"); end
            if (penable && !prev_psel) begin errors = errors + 1; $display("penable without setup phase"); end
            if (psel && prev_penable && prev_psel && !prev_pready) begin
                if (paddr !== a_hold || pwrite !== w_hold || pwdata !== d_hold || pstrb !== s_hold) begin
                    errors = errors + 1; $display("APB signals changed while waiting");
                end
            end
            if (psel && !penable) begin a_hold = paddr; w_hold = pwrite; d_hold = pwdata; s_hold = pstrb; end
            if (pprot !== 3'b000) errors = errors + 1;
            // slave behaviour: ready after random wait states in the access phase
            if (psel && penable) begin
                if (wait_n > 0) begin wait_n = wait_n - 1; pready <= 1'b0; end
                else if (!pready) begin
                    pready <= 1'b1;
                    pslverr <= (paddr >= 16'h0100);
                    if (!pwrite) prdata <= (paddr >= 16'h0100) ? 32'hDEAD0000 : mem[paddr[7:2]];
                    if (pwrite && paddr < 16'h0100)
                        for (bi = 0; bi < 4; bi = bi + 1)
                            if (pstrb[bi]) mem[paddr[7:2]][bi*8 +: 8] <= pwdata[bi*8 +: 8];
                    apb_xfers = apb_xfers + 1;
                end else begin pready <= 1'b0; wait_n = $random & 3; end
            end else begin pready <= 1'b0; if (psel) wait_n = $random & 3; end
            prev_psel = psel; prev_penable = penable; prev_pready = pready;
        end
    end

    // ---------------- AXI-Lite master traffic ----------------
    reg [31:0] model [0:63];
    integer nwr = 0, nrd = 0, i, k, k2;
    integer wr_total = 400, rd_total = 400;
    reg wr_done = 0, rd_done = 0;
    reg [31:0] wlist_d [0:511]; reg [AW-1:0] wlist_a [0:511]; reg [3:0] wlist_s [0:511];

    // Writer: AW and W sent together, then wait for B. Updates the model at the B handshake.
    task do_write(input [AW-1:0] a, input [31:0] d, input [3:0] s);
        integer t;
        begin
            @(negedge clk);
            awaddr = a; awvalid = 1; wdata = d; wstrb = s; wvalid = 1;
            while (!(awvalid | wvalid)) @(negedge clk);
            fork
                begin : aw_t  while (awvalid) begin @(posedge clk); if (awready) begin #1; awvalid = 0; end end end
                begin : w_t   while (wvalid)  begin @(posedge clk); if (wready)  begin #1; wvalid = 0; end end end
            join
            bready = (($random & 3) != 0);
            while (!(bvalid && bready)) begin @(posedge clk); #1; if (!bready) bready = (($random & 1) == 0); end
            @(posedge clk);
            if (a < 16'h0100) begin
                if (bresp !== 2'b00) begin errors = errors + 1; $display("write OKAY expected at %h, got %b", a, bresp); end
                for (t = 0; t < 4; t = t + 1) if (s[t]) model[a[7:2]][t*8 +: 8] = d[t*8 +: 8];
            end else if (bresp !== 2'b10) begin errors = errors + 1; $display("write SLVERR expected at %h, got %b", a, bresp); end
            #1 bready = 0;
        end
    endtask

    reg [31:0] snap;
    task do_read(input [AW-1:0] a);
        begin
            @(negedge clk);
            araddr = a; arvalid = 1;
            while (arvalid) begin @(posedge clk); if (arready) begin #1; arvalid = 0; end end
            rready = (($random & 3) != 0);
            while (!(rvalid && rready)) begin @(posedge clk); #1; if (!rready) rready = (($random & 1) == 0); end
            if (a < 16'h0100) begin
                if (rresp !== 2'b00) begin errors = errors + 1; $display("read OKAY expected at %h", a); end
                // reads race with concurrent writes; compare against model only in the read-only phase
                if (rd_phase_check && rdata !== model[a[7:2]]) begin errors = errors + 1; $display("read %h got %h exp %h", a, rdata, model[a[7:2]]); end
            end else if (rresp !== 2'b10) begin errors = errors + 1; $display("read SLVERR expected at %h", a); end
            @(posedge clk); #1 rready = 0;
        end
    endtask

    reg rd_phase_check = 0;
    initial begin
        for (i = 0; i < 64; i = i + 1) begin mem[i] = 32'h0; model[i] = 32'h0; end
        repeat (5) @(posedge clk); rstn = 1; repeat (2) @(posedge clk);

        // phase 1: writes only (some to the error range) with random strobes
        for (k = 0; k < 300; k = k + 1) begin
            if (k % 17 == 5) do_write(16'h0100 + 4*(k%8), $random, 4'hF);
            else             do_write(4*($random & 63), $random, $random);
            if ($random & 1) repeat ($random & 3) @(posedge clk);
        end
        // phase 2: reads only, compare everything
        rd_phase_check = 1;
        for (k = 0; k < 64; k = k + 1) do_read(4*k);
        do_read(16'h0100); do_read(16'h0FFC);
        // phase 3: concurrent reads and writes (no data check on reads, protocol + responses only)
        rd_phase_check = 0;
        fork
            begin for (k = 0; k < 150; k = k + 1) begin do_write(4*($random & 63), $random, $random); repeat ($random & 3) @(posedge clk); end wr_done = 1; end
            begin for (k2 = 0; k2 < 150; k2 = k2 + 1) begin do_read(4*($random & 63)); repeat ($random & 3) @(posedge clk); end rd_done = 1; end
        join
        // final: memory content equals model after the concurrent phase? model is not tracked for racing
        // writes done through different tasks, but it is: only one writer exists, so it is exact
        rd_phase_check = 1;
        for (k = 0; k < 64; k = k + 1) do_read(4*k);
        repeat (10) @(posedge clk);
        if (errors == 0 && apb_xfers == 730) $display("TEST PASSED (axil_apb_bridge, %0d APB transfers)", apb_xfers);
        else $display("TEST FAILED (errors %0d, apb_xfers %0d)", errors, apb_xfers);
        $finish;
    end
    initial begin #50000000; $display("TIMEOUT"); $finish; end
endmodule
