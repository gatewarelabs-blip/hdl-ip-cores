// Self-checking testbench: random packets, gaps and back-pressure, every output
// compared with a behavioural integer reference; then a full-rate latency check.
`timescale 1ns/1ps
module tb_matmul;
    parameter N = 4;
    localparam PKTS = 60, MAXR = 4096;

    reg clk = 0, rst = 1;
    always #5 clk = ~clk;

    reg  [N*8-1:0]  sd = 0;
    reg             sv = 0, sl = 0;
    wire            sr, mv, ml;
    reg             mr = 0;
    wire [N*32-1:0] md;

    matmul #(.N(N)) dut (.clk(clk), .rst(rst),
        .s_axis_tdata(sd), .s_axis_tvalid(sv), .s_axis_tready(sr), .s_axis_tlast(sl),
        .m_axis_tdata(md), .m_axis_tvalid(mv), .m_axis_tready(mr), .m_axis_tlast(ml));

    reg signed [7:0] B [0:N-1][0:N-1];
    reg signed [7:0] A [0:N-1];
    reg [N*32:0]     expq [0:MAXR-1];
    integer t_end = -1, stalls = 0, nexp = 0, ngot = 0, errors = 0, cyc = 0, fast = 0, t_in = -1, t_out = -1;

    always @(posedge clk) cyc <= cyc + 1;
    always @(posedge clk) mr <= fast || ($urandom % 3 != 0);

    always @(posedge clk) if (!rst && mv && mr) begin
        if (ngot >= nexp || {ml, md} !== expq[ngot]) begin
            errors = errors + 1;
            if (errors < 5) $display("mismatch at row %0d: %h", ngot, md);
        end
        ngot = ngot + 1;
    end
    always @(posedge clk) if (fast && mv && mr && t_out < 0) t_out = cyc;
    always @(posedge clk) if (fast && mv && mr && ml) t_end = cyc;
    always @(posedge clk) if (fast && dut.run && sv && !sr) stalls = stalls + 1;

    function signed [7:0] rnd8(input integer d);
        integer r;
        begin
            r = $urandom % 8;
            rnd8 = (r == 0) ? -8'sd128 : (r == 1) ? 8'sd127 : $urandom;
        end
    endfunction

    task beat(input [N*8-1:0] d, input last);
        begin
            while (!fast && $urandom % 4 == 0) @(negedge clk);
            sd = d; sl = last; sv = 1;
            @(posedge clk);
            while (!sr) @(posedge clk);
            @(negedge clk);
            sv = 0;
        end
    endtask

    task packet(input integer m, input extreme);
        integer r, j, k, i;
        reg [N*8-1:0]  d;
        reg [N*32-1:0] c;
        integer acc;
        begin
            for (r = 0; r < N; r = r + 1) begin
                for (j = 0; j < N; j = j + 1) begin
                    B[r][j] = extreme ? -8'sd128 : rnd8(0);
                    d[j*8 +: 8] = B[r][j];
                end
                beat(d, 1'b0);
            end
            for (i = 0; i < m; i = i + 1) begin
                for (k = 0; k < N; k = k + 1) begin
                    A[k] = extreme ? -8'sd128 : rnd8(0);
                    d[k*8 +: 8] = A[k];
                end
                for (j = 0; j < N; j = j + 1) begin
                    acc = 0;
                    for (k = 0; k < N; k = k + 1) acc = acc + $signed(A[k]) * $signed(B[k][j]);
                    c[j*32 +: 32] = acc;
                end
                expq[nexp] = {(i == m-1), c};
                nexp = nexp + 1;
                if (fast && i == 0) t_in = cyc;
                beat(d, i == m-1);
            end
        end
    endtask

    integer p;
    initial begin
        repeat (5) @(negedge clk);
        rst = 0;
        for (p = 0; p < PKTS; p = p + 1) packet(1 + $urandom % 40, p == 3);
        wait (ngot == nexp);
        repeat (10) @(negedge clk);
        fast = 1;
        repeat (3) @(negedge clk);
        packet(100, 1'b0);
        wait (ngot == nexp);
        repeat (10) @(negedge clk);
        $display("latency first A row -> first C row: %0d clocks (N=%0d)", t_out - t_in, N);
        if (t_out - t_in != 2*N + 2) errors = errors + 1;
        $display("full rate: 100 rows out in %0d clocks, %0d input stalls", t_end - t_out + 1, stalls);
        if (t_end - t_out != 99 || stalls != 0) errors = errors + 1;
        if (mv) errors = errors + 1;
        if (errors == 0) $display("TEST PASSED (%0d rows, N=%0d)", ngot, N);
        else             $display("TEST FAILED: %0d errors", errors);
        $finish;
    end

    initial begin
        #2000000 $display("TIMEOUT");
        $finish;
    end
endmodule
