// Testbench for bch_encoder / bch_decoder: the encoder output is checked against a
// bit-level polynomial division, then 0, 1, 2 and 3 random bit errors are injected.
`timescale 1ns/1ps
module tb_bch;
    localparam M = 6, K = 51, N = K + 2*M, BLOCKS = 120;
    // BCH(63,51) generator, (x^6+x+1)(x^6+x^4+x^2+x+1) = x^12+x^10+x^8+x^5+x^4+x^3+1
    localparam [12:0] G = 13'h1539;

    reg clk = 0;
    always #5 clk = ~clk;
    reg rst = 1;

    reg  ev = 0, ed = 0, dv = 0, dd = 0;
    wire er, eov, eod, eof_, eol, dr, ov, od, of_, ol, sv, sf;
    wire [1:0] sn;
    bch_encoder enc (.clk(clk), .rst(rst), .in_valid(ev), .in_data(ed), .in_ready(er),
                     .out_valid(eov), .out_data(eod), .out_first(eof_), .out_last(eol));
    bch_decoder dec (.clk(clk), .rst(rst), .in_valid(dv), .in_data(dd), .in_ready(dr),
                     .out_valid(ov), .out_data(od), .out_first(of_), .out_last(ol),
                     .stat_valid(sv), .stat_nerr(sn), .stat_fail(sf));

    reg [K-1:0] data, rxd;
    reg [N-1:0] cw, ref_cw, err;
    integer ne = 0, nd = 0, b, i, nerr, p, errors = 0, detected = 0, wrong3 = 0;

    function [N-1:0] encode_ref;
        input [K-1:0] d;
        reg [N-1:0] r;
        integer j;
        begin
            r = {d, {(2*M){1'b0}}};
            for (j = N - 1; j >= 2*M; j = j - 1)
                if (r[j]) r = r ^ ({{(N-13){1'b0}}, G} << (j - 2*M));
            encode_ref = {d, r[2*M-1:0]};
        end
    endfunction

    always @(posedge clk) begin
        if (eov) begin cw[N-1-ne] = eod; ne = ne + 1; end
        if (ov) begin rxd[K-1-nd] = od; nd = nd + 1; end
    end

    initial begin
        repeat (5) @(negedge clk);
        rst = 0;
        for (b = 0; b < BLOCKS; b = b + 1) begin
            data = {$random, $random};
            ne = 0;
            i = 0;
            while (i < K) begin
                @(negedge clk);
                ev = ($random & 7) != 0; ed = data[K-1-i];
                @(posedge clk);
                if (ev && er) i = i + 1;
            end
            @(negedge clk) ev = 0;
            wait (ne == N);
            ref_cw = encode_ref(data);
            if (cw !== ref_cw) begin errors = errors + 1; $display("block %0d: codeword %h, expected %h", b, cw, ref_cw); end

            nerr = b % 4;
            err = 0;
            while (nerr > 0) begin
                p = $urandom % N;
                if (!err[p]) begin err[p] = 1; nerr = nerr - 1; end
            end
            if (b == 1) err = {{1'b1}, {(N-1){1'b0}}};        // first and last positions
            if (b == 2) begin err = 0; err[0] = 1; err[N-1] = 1; end
            nd = 0;
            i = 0;
            while (i < N) begin
                @(negedge clk);
                dv = ($random & 7) != 0; dd = cw[N-1-i] ^ err[N-1-i];
                @(posedge clk);
                if (dv && dr) i = i + 1;
            end
            @(negedge clk) dv = 0;
            @(posedge clk);
            while (!sv) @(posedge clk);
            @(negedge clk);
            nerr = b % 4;
            if (nerr < 3) begin
                if (rxd !== data || sf || sn !== nerr[1:0] || nd != K) begin
                    errors = errors + 1;
                    $display("block %0d (%0d errors): data %h expected %h, nerr %0d fail %b", b, nerr, rxd, data, sn, sf);
                end
            end else if (sf) detected = detected + 1;
            else wrong3 = wrong3 + 1;
        end
        if (errors == 0 && detected > 0)
            $display("TEST PASSED (%0d blocks; 3-error blocks: %0d flagged, %0d beyond the code's reach)", BLOCKS, detected, wrong3);
        else $display("TEST FAILED (%0d errors)", errors);
        $finish;
    end

    initial begin
        #2000000 $display("TIMEOUT / TEST FAILED");
        $finish;
    end
endmodule
