`timescale 1ns/1ps
// encoder -> error injection -> decoder, back-to-back blocks, 0 .. T+2 errors
module rs_chk #(
    parameter M = 8, parameter POLY = 285, parameter T = 8, parameter NS = 204,
    parameter FCR = 0, parameter NB = 36, parameter REFCHK = 0
) (
    input wire clk, input wire rst, output reg done, output reg [31:0] errs,
    output reg [31:0] n_corr_blocks, output reg [31:0] n_fail_blocks
);
    localparam K = NS - 2*T;
    localparam MAXE = T + 3;

    // ---------------- encoder ----------------
    reg          e_valid = 0;
    reg [M-1:0]  e_data = 0;
    wire         e_ready, eo_valid, eo_first, eo_last;
    wire [M-1:0] eo_data;
    rs_encoder #(.M(M), .POLY(POLY), .T(T), .NS(NS), .FCR(FCR)) enc (
        .clk(clk), .rst(rst), .in_valid(e_valid), .in_data(e_data), .in_ready(e_ready),
        .out_valid(eo_valid), .out_data(eo_data), .out_first(eo_first), .out_last(eo_last));

    // ---------------- decoder ----------------
    wire         d_valid = eo_valid;
    wire [M-1:0] d_data;
    wire         do_valid, do_first, do_last, do_fail;
    wire [M-1:0] do_data;
    wire [$clog2(T+1):0] do_nerr;

    // error injection
    reg [M-1:0] emask [0:NB*NS-1];
    integer     ecount [0:NB-1];
    reg [M-1:0] msg [0:NB*K-1];
    reg [M-1:0] cw  [0:NB*NS-1];
    integer eb = 0, ei = 0;                 // encoder-output block / index
    assign d_data = eo_data ^ emask[eb*NS + ei];

    rs_decoder #(.M(M), .POLY(POLY), .T(T), .NS(NS), .FCR(FCR)) dec (
        .clk(clk), .rst(rst), .in_valid(d_valid), .in_data(d_data),
        .out_valid(do_valid), .out_data(do_data), .out_first(do_first), .out_last(do_last),
        .out_nerr(do_nerr), .out_fail(do_fail));

    integer b, e, p, k, mi = 0, mb = 0;
    reg [M-1:0] v;
    initial begin
        done = 0; errs = 0; n_corr_blocks = 0; n_fail_blocks = 0;
        for (b = 0; b < NB * NS; b = b + 1) emask[b] = 0;
        for (b = 0; b < NB; b = b + 1) begin
            ecount[b] = b % MAXE;
            for (e = 0; e < ecount[b]; e = e + 1) begin
                p = {$random} % NS;
                while (emask[b*NS + p] != 0) p = {$random} % NS;
                v = 0;
                while (v == 0) v = {$random};
                emask[b*NS + p] = v;
            end
            for (k = 0; k < K; k = k + 1)
                msg[b*K + k] = (REFCHK && b == 0) ? ((k * 7 + 3) & ((1 << M) - 1)) : {$random};
        end
    end

    // ---------------- source ----------------
    always @(negedge clk) if (!rst) begin
        if (mb < NB) begin
            e_valid = 1; e_data = msg[mb*K + mi];
        end else e_valid = 0;
    end
    always @(posedge clk) if (!rst && e_valid && e_ready) begin
        if (mi == K - 1) begin mi = 0; mb = mb + 1; end else mi = mi + 1;
    end

    // record codewords + step the injection pointer
    always @(posedge clk) if (!rst && eo_valid) begin
        cw[eb*NS + ei] = eo_data;
        if (ei == NS - 1) begin ei = 0; eb = eb + 1; end else ei = ei + 1;
    end

    // reference parity (RS(204,188), T=8, FCR=0) from an independent Python model
    reg [7:0] refp [0:15];
    initial begin
        {refp[0],refp[1],refp[2],refp[3],refp[4],refp[5],refp[6],refp[7]} =
            {8'd63,8'd129,8'd20,8'd200,8'd242,8'd123,8'd229,8'd131};
        {refp[8],refp[9],refp[10],refp[11],refp[12],refp[13],refp[14],refp[15]} =
            {8'd155,8'd254,8'd95,8'd243,8'd76,8'd118,8'd31,8'd97};
    end
    // ---------------- checker ----------------
    integer ob = 0, oi = 0;
    always @(posedge clk) if (!rst && do_valid) begin
        if (do_data !== cw[ob*NS + oi]) begin
            if (ecount[ob] <= T) begin
                errs = errs + 1;
                if (errs < 10) $display("[%0d,%0d,%0d] blk %0d idx %0d (nerr=%0d) got %h exp %h",
                                        M, T, NS, ob, oi, ecount[ob], do_data, cw[ob*NS + oi]);
            end
        end
        if ((oi == 0) !== (do_first === 1'b1)) begin errs = errs + 1; $display("first flag"); end
        if (do_last) begin
            if (oi != NS - 1) begin errs = errs + 1; $display("last flag position %0d", oi); end
            if (ecount[ob] <= T) begin
                if (do_fail) begin errs = errs + 1; $display("[%0d] blk %0d false fail (nerr=%0d)", T, ob, ecount[ob]); end
                if (do_nerr !== ecount[ob]) begin errs = errs + 1; $display("[%0d] blk %0d nerr %0d exp %0d", T, ob, do_nerr, ecount[ob]); end
                n_corr_blocks = n_corr_blocks + 1;
            end else begin
                // beyond capability: must be flagged for large codes (miscorrection odds ~1/T!)
                if (T >= 4 && !do_fail) begin errs = errs + 1; $display("[%0d] blk %0d (nerr=%0d) not flagged", T, ob, ecount[ob]); end
                if (do_fail) n_fail_blocks = n_fail_blocks + 1;
            end
        end
        if (do_last) begin oi = 0; ob = ob + 1; end else oi = oi + 1;
    end

    // parity cross-check against the Python reference (block 0 of the DVB code)
    integer pi;
    initial begin
        wait (!rst);
        wait (eb >= 1);
        if (REFCHK)
            for (pi = 0; pi < 16; pi = pi + 1)
                if (cw[K + pi] !== refp[pi]) begin
                    errs = errs + 1; $display("parity[%0d] = %0d, python reference %0d", pi, cw[K + pi], refp[pi]);
                end
    end

    initial begin
        wait (!rst);
        wait (ob == NB);
        repeat (5) @(posedge clk);
        done = 1;
    end
endmodule

module tb_reed_solomon;
    reg clk = 0, rst = 1;
    always #5 clk = ~clk;
    wire [3:0] d; wire [31:0] e0, e1, e2, e3, c0, c1, c2, c3, f0, f1, f2, f3;

    // DVB-T / DVB-C style RS(204,188), t=8 (shortened 255,239), first root alpha^0
    rs_chk #(.M(8), .POLY(285), .T(8), .NS(204), .FCR(0), .NB(33), .REFCHK(1)) k0 (clk, rst, d[0], e0, c0, f0);
    // full length RS(255,239), first root alpha^1
    rs_chk #(.M(8), .POLY(285), .T(8), .NS(255), .FCR(1), .NB(22)) k1 (clk, rst, d[1], e1, c1, f1);
    // small shortened code RS(48,40), t=4, FCR=112 (CCSDS-like root start)
    rs_chk #(.M(8), .POLY(285), .T(4), .NS(48), .FCR(112), .NB(49)) k2 (clk, rst, d[2], e2, c2, f2);
    // GF(16): RS(15,11), t=2, POLY x^4+x+1
    rs_chk #(.M(4), .POLY(19), .T(2), .NS(15), .FCR(1), .NB(40)) k3 (clk, rst, d[3], e3, c3, f3);

    initial begin
        repeat (6) @(posedge clk); rst = 0;
        fork : w
            begin wait (&d); disable w; end
            begin #100000000; $display("TIMEOUT"); disable w; end
        join
        $display("corrected blocks: %0d %0d %0d %0d   flagged (>t errors): %0d %0d %0d %0d",
                 c0, c1, c2, c3, f0, f1, f2, f3);
        if ((&d) && (e0|e1|e2|e3) == 0) $display("TEST PASSED (reed_solomon, 4 codes)");
        else $display("TEST FAILED (done=%b errs %0d %0d %0d %0d)", d, e0, e1, e2, e3);
        $finish;
    end
endmodule
