`timescale 1ns/1ps
module tb_rr_arbiter;
    localparam N = 5;
    reg clk = 0, rst = 1;
    always #5 clk = ~clk;
    reg  [N-1:0] req = 0;
    reg          advance = 1;
    reg  [N-1:0] cfg_en = {N{1'b1}};
    reg          cfg_fixed = 0;
    wire [N-1:0] grant;
    wire         gv;

    rr_arbiter #(.N(N)) dut (.clk(clk), .rst(rst), .req(req), .cfg_en(cfg_en), .cfg_fixed(cfg_fixed), .advance(advance),
                             .grant(grant), .grant_valid(gv));

    integer errors = 0, i, cyc, last;
    reg [N-1:0] held;
    integer wait_cnt [0:N-1];
    integer seq_ok = 0;

    // monitor
    always @(posedge clk) if (!rst) begin
        if ((grant & ~(req & cfg_en)) !== 0) begin errors = errors + 1; $display("grant not subset of req"); end
        if ((grant & (grant - 1)) !== 0) begin errors = errors + 1; $display("grant not one-hot"); end
        if ((grant == 0) !== ((req & cfg_en) == 0)) begin errors = errors + 1; $display("grant zero mismatch"); end
        for (i = 0; i < N; i = i + 1) begin
            if (!req[i] || !cfg_en[i]) wait_cnt[i] = 0;
            else if (grant[i])  wait_cnt[i] = 0;
            else if (grant != 0 && advance && !cfg_fixed) begin
                wait_cnt[i] = wait_cnt[i] + 1;
                if (wait_cnt[i] > N-1) begin errors = errors + 1; $display("starvation of %0d", i); end
            end
        end
    end

    initial begin
        for (i = 0; i < N; i = i + 1) wait_cnt[i] = 0;
        repeat (3) @(negedge clk); rst = 0;

        // 1) all request: strict rotation 0,1,2,3,4,0,...
        req = {N{1'b1}};
        last = -1;
        for (cyc = 0; cyc < 3*N; cyc = cyc + 1) begin
            #1;
            if (grant !== (1 << (cyc % N))) begin
                errors = errors + 1; $display("rotation: cyc %0d grant %b", cyc, grant);
            end
            @(negedge clk);
        end

        // 2) random requests, always advancing
        for (cyc = 0; cyc < 20000; cyc = cyc + 1) begin
            @(negedge clk);
            req = $random;
            advance = ($random & 3) != 0;
        end

        // 3) pointer holds when advance = 0
        req = 5'b11111; advance = 0;
        repeat (2) @(negedge clk);
        held = grant;
        repeat (4) begin @(negedge clk); if (grant !== held) begin errors = errors + 1; $display("grant moved w/o advance"); end end

        // 4) run-time masks: disabled requesters never win; fixed-priority mode picks the lowest index
        cfg_en = 5'b10110; req = 5'b11111; advance = 1;
        repeat (20) begin @(negedge clk); if (grant & ~cfg_en) begin errors = errors + 1; $display("masked requester granted"); end end
        cfg_fixed = 1; req = 5'b11110; cfg_en = 5'b11111;
        repeat (5) begin @(negedge clk); if (grant !== 5'b00010) begin errors = errors + 1; $display("fixed priority wrong %b", grant); end end
        req = 5'b00000; cfg_en = 5'b11111; cfg_fixed = 0;
        if (errors == 0) $display("TEST PASSED (rr_arbiter)");
        else             $display("TEST FAILED (%0d errors)", errors);
        $finish;
    end
endmodule
