`timescale 1ns/1ps
module tb_ddc;
    localparam W = 16, R = 16, N = 4;
    localparam real PI = 3.14159265358979;
    localparam [31:0] FTW = 32'h3333_3333;            // ~0.2 fs
    localparam real FL = 1.0 * 32'h3333_3333 / 4294967296.0;
    localparam real A = 20000.0;

    reg clk = 0, rst = 1;
    always #5 clk = ~clk;
    reg in_valid = 0;
    reg signed [W-1:0] in_data = 0;
    wire out_valid;
    wire signed [W-1:0] out_i, out_q;

    ddc #(.W(W), .CIC_N(N), .CIC_R(R)) dut (
        .clk(clk), .rst(rst), .ftw(FTW), .in_valid(in_valid), .in_data(in_data),
        .out_valid(out_valid), .out_i(out_i), .out_q(out_q));

    real fin, delta = 0.0;
    integer n = 0, nout = 0, errors = 0, ph = 0;
    real mag, hexp, eph, dphi, prevph, ang, sumI = 0, sumQ = 0;
    integer cnt = 0;

    // ADC model: tone at fin, valid on 2 of every 3 clocks
    always @(negedge clk) if (!rst) begin
        ph = ph + 1;
        if (ph % 3 != 0) begin
            in_data = $rtoi(A * $cos(2.0 * PI * fin * n));
            in_valid = 1; n = n + 1;
        end else in_valid = 0;
    end

    always @(posedge clk) if (out_valid) begin
        nout = nout + 1;
        if (nout > 40) begin
            mag = $sqrt($itor(out_i) * out_i + $itor(out_q) * out_q);
            ang = $atan2($itor(out_q), $itor(out_i));
            if (cnt > 0) begin
                dphi = ang - prevph;
                if (dphi >  PI) dphi = dphi - 2.0 * PI;
                if (dphi < -PI) dphi = dphi + 2.0 * PI;
                sumI = sumI + mag;                 // reuse as accumulators
                sumQ = sumQ + dphi;
            end
            prevph = ang; cnt = cnt + 1;
        end
    end

    function real hcic(input real f);   // |CIC(f)| per output stage, gain 1
        real num, den;
        begin
            if (f == 0.0) hcic = 1.0;
            else begin
                num = $sin(PI * f * R); den = R * $sin(PI * f);
                hcic = (num / den); if (hcic < 0) hcic = -hcic;
                hcic = $pow(hcic, N);
            end
        end
    endfunction

    task run_case(input real d);
        begin
            rst = 1; repeat (4) @(negedge clk); n = 0; ph = 0; nout = 0; cnt = 0; sumI = 0; sumQ = 0;
            delta = d; fin = FL + d; rst = 0;
            wait (nout > 40 + 200);
            @(negedge clk);
            // average magnitude and phase step per output sample
            mag  = sumI / cnt;
            dphi = sumQ / cnt;
            hexp = (A / 2.0) * hcic(d) * 0.9997;
            eph  = 2.0 * PI * d * R;
            $display("delta=%0f fs : mag=%0f (exp %0f)  dphi=%0f rad (exp %0f)", d, mag, hexp, dphi, eph);
            if (mag < hexp * 0.98 || mag > hexp * 1.02) begin errors = errors + 1; $display("  magnitude out of range"); end
            if (d == 0.0) begin
                if (dphi > 0.01 || dphi < -0.01) begin errors = errors + 1; $display("  phase should be static"); end
            end else if (((dphi - eph) > 0.05 * ((eph < 0) ? -eph : eph) + 0.002) || ((eph - dphi) > 0.05 * ((eph < 0) ? -eph : eph) + 0.002)) begin
                errors = errors + 1; $display("  phase step out of range");
            end
        end
    endtask

    initial begin
        fin = FL;
        repeat (4) @(negedge clk);
        run_case(0.0);
        run_case(0.0021);
        run_case(-0.0035);
        if (errors == 0) $display("TEST PASSED (ddc)");
        else             $display("TEST FAILED (%0d errors)", errors);
        $finish;
    end
    initial begin #200000000; $display("TIMEOUT"); $finish; end
endmodule
