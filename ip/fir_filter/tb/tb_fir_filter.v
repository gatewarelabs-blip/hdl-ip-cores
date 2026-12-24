`timescale 1ns/1ps
module tb_fir_filter;
    localparam N = 9, W = 16, CW = 12, OUT_W = 16, SHIFT = 10, NS = 3000;
    // taps 0..8 = -12, 0, 85, 250, 330, 250, 85, 0, -12   (packed, tap0 = LSBs)
    localparam [N*CW-1:0] COEFFS = {12'hFF4, 12'h000, 12'h055, 12'h0FA, 12'h14A,
                                    12'h0FA, 12'h055, 12'h000, 12'hFF4};

    reg clk = 0, rst = 1;
    always #5 clk = ~clk;
    reg in_valid = 0;
    reg signed [W-1:0] in_data = 0;
    wire out_valid;
    wire signed [OUT_W-1:0] out_data;

    fir_filter #(.N(N), .W(W), .CW(CW), .OUT_W(OUT_W), .SHIFT(SHIFT), .COEFFS(COEFFS)) dut (
        .clk(clk), .rst(rst), .in_valid(in_valid), .in_data(in_data),
        .out_valid(out_valid), .out_data(out_data));

    integer c [0:N-1];
    integer x [0:NS-1];
    integer ni = 0, no = 0, errors = 0, sat_cnt = 0, i, acc, expv;

    initial begin
        c[0] = -12; c[1] = 0; c[2] = 85; c[3] = 250; c[4] = 330; c[5] = 250; c[6] = 85; c[7] = 0; c[8] = -12;
    end

    always @(negedge clk) if (!rst) begin
        if (ni < NS && (($random & 7) != 0)) begin
            if ((ni / 100) % 5 == 4) x[ni] = (ni % 2) ? 32767 : -32768;      // full-scale bursts (saturation)
            else                     x[ni] = ($random % 20000);
            in_data = x[ni]; in_valid = 1; ni = ni + 1;
        end else in_valid = 0;
    end

    always @(posedge clk) if (out_valid) begin
        acc = 0;
        for (i = 0; i < N; i = i + 1)
            if (no - i >= 0) acc = acc + c[i] * x[no - i];
        expv = (acc + (1 << (SHIFT - 1))) >>> SHIFT;
        if (expv > 32767)  begin expv = 32767;  sat_cnt = sat_cnt + 1; end
        if (expv < -32768) begin expv = -32768; sat_cnt = sat_cnt + 1; end
        if (out_data !== expv) begin
            errors = errors + 1;
            if (errors < 8) $display("idx %0d got %0d exp %0d", no, out_data, expv);
        end
        no = no + 1;
    end

    initial begin
        repeat (4) @(negedge clk); rst = 0;
        wait (no == NS);
        repeat (3) @(negedge clk);
        $display("checked %0d outputs (%0d saturated)", no, sat_cnt);
        if (errors == 0) $display("TEST PASSED (fir_filter)");
        else             $display("TEST FAILED (%0d errors)", errors);
        $finish;
    end
    initial begin #5000000; $display("TIMEOUT"); $finish; end
endmodule
