// Testbench for ldpc_encoder / ldpc_decoder: the encoder must produce the reference codeword;
// the decoder must give the reference model's bits, iteration count and status (tb/ldpc_vec.v).
`timescale 1ns/1ps
module tb_ldpc;
    reg clk = 0;
    always #5 clk = ~clk;
    reg rst = 1;

    ldpc_vec v();

    reg ev = 0, ed = 0, dv = 0;
    reg signed [5:0] llr = 0;
    wire er, eov, eod, eof_, eol, dr, ov, od, of_, ol, sv, sok;
    wire [7:0] sit;
    ldpc_encoder enc (.clk(clk), .rst(rst), .in_valid(ev), .in_data(ed), .in_ready(er),
                      .out_valid(eov), .out_data(eod), .out_first(eof_), .out_last(eol));
    ldpc_decoder dec (.clk(clk), .rst(rst), .in_valid(dv), .in_llr(llr), .in_ready(dr),
                      .out_valid(ov), .out_data(od), .out_first(of_), .out_last(ol),
                      .stat_valid(sv), .stat_iter(sit), .stat_ok(sok));

    reg [431:0] got;
    reg [215:0] dgot;
    integer b, i, ne, nd, errors = 0, cyc = 0, t0;

    always @(posedge clk) begin
        cyc = cyc + 1;
        if (eov) begin got[ne] = eod; ne = ne + 1; end
        if (ov) begin dgot[nd] = od; nd = nd + 1; end
    end

    initial begin
        repeat (5) @(negedge clk);
        rst = 0;
        for (b = 0; b < v.NB; b = b + 1) begin
            ne = 0; i = 0;
            while (i < 216) begin
                @(negedge clk);
                ev = ($random & 7) != 0; ed = v.cw[b][i];
                @(posedge clk);
                if (ev && er) i = i + 1;
            end
            @(negedge clk) ev = 0;
            @(posedge clk);
            while (!(eov && eol)) @(posedge clk);
            @(negedge clk);
            if (got !== v.cw[b] || ne != 432) begin errors = errors + 1; $display("block %0d: encoder wrong", b); end

            nd = 0; i = 0;
            while (i < 432) begin
                @(negedge clk);
                dv = ($random & 7) != 0; llr = v.llr[b*432 + i];
                @(posedge clk);
                if (dv && dr) i = i + 1;
            end
            @(negedge clk) dv = 0;
            t0 = cyc;
            @(posedge clk);
            while (!sv) @(posedge clk);
            if (dgot !== v.hard[b] || nd != 216 || sit != v.iters[b] || sok !== v.good[b][0]) begin
                errors = errors + 1;
                $display("block %0d: iter %0d ok %b, model %0d %0d, %0d bits differ", b, sit, sok, v.iters[b], v.good[b], dgot !== v.hard[b]);
            end
            $display("block %0d: decoded in %0d clocks, %0d iterations, ok=%b", b, cyc - t0, sit, sok);
            @(negedge clk);
        end
        if (errors == 0) $display("TEST PASSED (%0d blocks encoded and decoded, bit-exact with the model)", v.NB);
        else $display("TEST FAILED (%0d errors)", errors);
        $finish;
    end

    initial begin
        #20000000 $display("TIMEOUT / TEST FAILED (block %0d)", b);
        $finish;
    end
endmodule
