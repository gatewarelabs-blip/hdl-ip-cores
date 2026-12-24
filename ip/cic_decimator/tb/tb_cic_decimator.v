`timescale 1ns/1ps
// Basic CIC: impulse response must be a polyphase slice of (boxcar_R)^N (phase searched),
// random input must equal that response convolved with the input, DC step settles to R^N*A.
// OUT_W = BW so the full-width result is visible.
module cic_chk #(parameter R = 5) (
    input wire clk, input wire rst, output reg done, output reg [31:0] errs
);
    localparam W = 12, N = 3, NIN = 400;
    localparam BW = W + N * $clog2(R);

    reg in_valid = 0;
    reg signed [W-1:0] in_data = 0;
    wire out_valid;
    wire signed [BW-1:0] out_data;
    reg rst_i = 1;
    wire rst_c = rst | rst_i;

    cic_decimator #(.W(W), .N(N), .R(R), .OUT_W(BW)) dut (
        .clk(clk), .rst(rst_c), .in_valid(in_valid), .in_data(in_data), .out_valid(out_valid), .out_data(out_data));

    integer h [0:63];
    integer xarr [0:NIN-1];
    integer yarr [0:NIN-1];
    integer ny, hlen, phi, found, i, j, k, ph, ok, n, acc, tmp [0:63], ex;

    always @(posedge clk) if (out_valid && !rst_c) begin yarr[ny] = out_data; ny = ny + 1; end

    task run(input integer mode);
        integer t;
        begin
            rst_i = 1; repeat (3) @(negedge clk); rst_i = 0; ny = 0;
            for (t = 0; t < NIN; t = t + 1) begin
                case (mode)
                    0: xarr[t] = (t == 0) ? 100 : 0;
                    1: xarr[t] = ($random % 2000);
                    default: xarr[t] = 1000;
                endcase
                while (($random & 3) == 0) begin in_valid = 0; @(negedge clk); end
                in_valid = 1; in_data = xarr[t]; @(negedge clk);
            end
            in_valid = 0; repeat (20) @(negedge clk);
        end
    endtask

    initial begin
        done = 0; errs = 0;
        wait (!rst);
        hlen = 1; h[0] = 1;
        for (i = 0; i < N; i = i + 1) begin
            for (j = 0; j < 64; j = j + 1) tmp[j] = 0;
            for (j = 0; j < hlen; j = j + 1)
                for (k = 0; k < R; k = k + 1) tmp[j+k] = tmp[j+k] + h[j];
            hlen = hlen + R - 1;
            for (j = 0; j < hlen; j = j + 1) h[j] = tmp[j];
        end

        run(0);
        phi = 0; found = 0;
        for (ph = -(R*N+R); ph < R; ph = ph + 1) begin
            ok = 1;
            for (k = 0; k < NIN/R - 2; k = k + 1) begin
                n = ph + k*R;
                ex = (n >= 0 && n < hlen) ? 100 * h[n] : 0;
                if (yarr[k] !== ex) ok = 0;
            end
            if (ok && !found) begin phi = ph; found = 1; end
        end
        if (!found) begin errs = errs + 1; $display("[R=%0d] impulse response mismatch", R); end

        run(1);
        if (found)
            for (k = 0; k < NIN/R - 2; k = k + 1) begin
                acc = 0;
                for (n = 0; n < NIN; n = n + 1)
                    if ((phi + k*R - n) >= 0 && (phi + k*R - n) < hlen)
                        acc = acc + xarr[n] * h[phi + k*R - n];
                if (yarr[k] !== acc) begin
                    errs = errs + 1;
                    if (errs < 5) $display("[R=%0d] random idx %0d got %0d exp %0d", R, k, yarr[k], acc);
                end
            end
        if (ny != NIN / R) begin errs = errs + 1; $display("[R=%0d] output count %0d expected %0d", R, ny, NIN/R); end

        run(2);
        ex = 1000 * R*R*R;
        if (yarr[ny-1] !== ex) begin errs = errs + 1; $display("[R=%0d] DC gain %0d exp %0d", R, yarr[ny-1], ex); end
        done = 1;
    end
endmodule

module tb_cic_decimator;
    reg clk = 0, rst = 1;
    always #5 clk = ~clk;
    wire [3:0] d; wire [31:0] e0, e1, e2, e3;
    cic_chk #(.R(5)) k0 (clk, rst, d[0], e0);
    cic_chk #(.R(3)) k1 (clk, rst, d[1], e1);
    cic_chk #(.R(8)) k2 (clk, rst, d[2], e2);
    cic_chk #(.R(2)) k3 (clk, rst, d[3], e3);
    initial begin
        repeat (4) @(posedge clk); rst = 0;
        fork : w
            begin wait (&d); disable w; end
            begin #100000000; $display("TIMEOUT"); disable w; end
        join
        if ((&d) && (e0|e1|e2|e3) == 0) $display("TEST PASSED (cic_decimator, R=2,3,5,8)");
        else $display("TEST FAILED (done=%b errs=%0d %0d %0d %0d)", d, e0, e1, e2, e3);
        $finish;
    end
endmodule
