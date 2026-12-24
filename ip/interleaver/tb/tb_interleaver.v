`timescale 1ns/1ps
// Part 1: block row-column interleaver -> deinterleaver chain for several geometries,
//         checked against an independent permutation model, back-to-back and with gaps.
// Part 2: convolutional interleaver, several (B, M) configs, model = explicit per-branch
//         shift registers; chain delay (B-1)*M*B checked.

module blk_chk #(parameter ROWS = 4, parameter COLS = 3, parameter FRAMES = 5, parameter GAP = 0) (
    input wire clk, input wire rst, output reg done, output reg [31:0] errs
);
    localparam DW = 12, L = ROWS * COLS;
    reg in_valid = 0; reg [DW-1:0] in_data = 0;
    wire a_ready, a_idle, a_v, a_first, a_last; wire [DW-1:0] a_d;
    wire b_ready, b_idle, b_v, b_first, b_last; wire [DW-1:0] b_d;

    interleaver #(.DW(DW), .ROWS(ROWS), .COLS(COLS), .DEINT(0)) ia (.clk(clk), .rst(rst),
        .idle(a_idle), .in_valid(in_valid), .in_data(in_data), .in_ready(a_ready),
        .out_valid(a_v), .out_data(a_d), .out_first(a_first), .out_last(a_last));
    interleaver #(.DW(DW), .ROWS(ROWS), .COLS(COLS), .DEINT(1)) ib (.clk(clk), .rst(rst),
        .idle(b_idle), .in_valid(a_v), .in_data(a_d), .in_ready(b_ready),
        .out_valid(b_v), .out_data(b_d), .out_first(b_first), .out_last(b_last));

    reg [DW-1:0] xi [0:FRAMES*L-1];
    integer nin = 0, oa = 0, ob = 0, drops = 0, i, j, row, col, perm_j;
    integer perm [0:L-1];

    initial begin
        done = 0; errs = 0;
        for (j = 0; j < L; j = j + 1) begin col = j / ROWS; row = j % ROWS; perm[j] = row * COLS + col; end
        for (i = 0; i < FRAMES*L; i = i + 1) xi[i] = {$random};
        wait (!rst);
        repeat (3) @(posedge clk);
        while (nin < FRAMES*L) begin
            @(negedge clk);
            if (GAP && ({$random} & 3) == 0) in_valid = 0;
            else begin
                in_valid = 1; in_data = xi[nin];
                @(posedge clk);
                if (a_ready) nin = nin + 1;
                #1;
            end
        end
        @(negedge clk); in_valid = 0;
        wait (ob == FRAMES*L);
        repeat (3) @(negedge clk);
        if (drops != 0) begin errs = errs + 1; $display("[%0dx%0d] deinterleaver input drops %0d", ROWS, COLS, drops); end
        done = 1;
    end

    always @(posedge clk) if (a_v) begin
        if (a_d !== xi[(oa / L) * L + perm[oa % L]]) begin
            errs = errs + 1; if (errs < 5) $display("[%0dx%0d] interleaver out %0d got %h exp %h", ROWS, COLS, oa, a_d, xi[(oa / L) * L + perm[oa % L]]);
        end
        if ((oa % L == 0) !== (a_first === 1'b1)) begin errs = errs + 1; $display("[%0dx%0d] a_first at %0d", ROWS, COLS, oa); end
        if ((oa % L == L - 1) !== (a_last === 1'b1)) begin errs = errs + 1; $display("[%0dx%0d] a_last at %0d", ROWS, COLS, oa); end
        oa = oa + 1;
    end
    always @(posedge clk) if (b_v) begin
        if (b_d !== xi[ob]) begin
            errs = errs + 1; if (errs < 5) $display("[%0dx%0d] deinterleaver out %0d got %h exp %h", ROWS, COLS, ob, b_d, xi[ob]);
        end
        ob = ob + 1;
    end
    always @(posedge clk) if (a_v && !b_ready) drops = drops + 1;
endmodule

// ----------------------------------------------------------------------------
module cv_chk #(
    parameter B = 4, parameter M = 3, parameter FSYNC = 0, parameter GAPS = 0, parameter N = 3000
) (
    input wire clk, input wire rst, output reg done, output reg [31:0] errs
);
    localparam DW = 10, MAXD = (B * M) + 2;
    reg in_valid = 0, in_first = 0;
    reg [DW-1:0] in_data = 0;
    wire a_v, b_v; wire [DW-1:0] a_d, b_d;
    reg [1:0] vq = 0; reg [1:0] fq = 0;                 // align the deinterleaver's sync with latency 2

    conv_interleaver #(.DW(DW), .B(B), .M(M), .DEINT(0)) ci (.clk(clk), .rst(rst),
        .in_valid(in_valid), .in_first(in_first), .in_data(in_data), .out_valid(a_v), .out_data(a_d));
    // sync flag travels with the data: 2 clock latency
    reg [1:0] f_pipe = 0, v_pipe = 0;
    always @(posedge clk) begin f_pipe <= {f_pipe[0], in_valid & in_first}; v_pipe <= {v_pipe[0], in_valid}; end
    wire dfirst = f_pipe[1] & a_v;
    conv_interleaver #(.DW(DW), .B(B), .M(M), .DEINT(1)) di (.clk(clk), .rst(rst),
        .in_valid(a_v), .in_first(dfirst), .in_data(a_d), .out_valid(b_v), .out_data(b_d));

    // ----- independent model: explicit shift registers per branch -----
    reg [DW-1:0] sr [0:B*MAXD-1];
    integer br_m, nsym, len_i, k, bidx;
    reg [DW-1:0] expq [0:N+8];
    reg [DW-1:0] xs [0:N+8];
    integer ne = 0, no = 0, nb = 0, nsrc = 0, ndl = 0;
    reg [DW-1:0] oldv;
    integer ii;

    initial begin
        done = 0; errs = 0; br_m = 0;
        for (ii = 0; ii < B*MAXD; ii = ii + 1) sr[ii] = 0;
        wait (!rst);
        repeat (2) @(posedge clk);
        while (nsrc < N) begin
            @(negedge clk);
            if (GAPS && ({$random} & 3) == 0) in_valid = 0;
            else begin
                in_valid = 1; in_data = {$random};
                in_first = (FSYNC != 0) && (nsrc % FSYNC == 0);
                // model
                if (in_first) br_m = 0;
                len_i = br_m * M;
                if (len_i == 0) oldv = in_data;
                else begin
                    oldv = sr[br_m*MAXD + len_i - 1];
                    for (k = len_i - 1; k > 0; k = k - 1) sr[br_m*MAXD + k] = sr[br_m*MAXD + k - 1];
                    sr[br_m*MAXD] = in_data;
                end
                expq[ne] = oldv; xs[ne] = in_data; ne = ne + 1;
                br_m = (br_m == B - 1) ? 0 : br_m + 1;
                nsrc = nsrc + 1;
            end
        end
        @(negedge clk); in_valid = 0; in_first = 0;
        repeat (20) @(negedge clk);
        done = 1;
    end

    always @(posedge clk) if (a_v) begin
        if (a_d !== expq[no] && !(ci.TARGET == "ASIC" && expq[no] === {DW{1'b0}} && ^a_d === 1'bx)) begin errs = errs + 1; if (errs < 4) $display("[B=%0d M=%0d] interleaver sym %0d got %h exp %h", B, M, no, a_d, expq[no]); end
        no = no + 1;
    end
    // chain: output n equals input n - (B-1)*M*B  (only meaningful when sync stays on the B grid)
    always @(posedge clk) if (b_v) begin
        if (nb >= (B - 1) * M * B && b_d !== xs[nb - (B - 1) * M * B]) begin
            errs = errs + 1; if (errs < 4) $display("[B=%0d M=%0d] chain sym %0d got %h exp %h", B, M, nb, b_d, xs[nb - (B - 1) * M * B]);
        end
        nb = nb + 1;
    end
endmodule

module tb_interleaver;
    wire [4:0] d; wire [3:0] bd; wire [31:0] e0, e1, e2, e3, e4, f0, f1, f2, f3;
    reg clk = 0, rst = 1;
    always #5 clk = ~clk;
    cv_chk #(.B(4),  .M(3),  .FSYNC(0))               c0 (clk, rst, d[0], e0);
    cv_chk #(.B(12), .M(17), .FSYNC(204), .GAPS(1))   c1 (clk, rst, d[1], e1);
    cv_chk #(.B(1),  .M(5),  .FSYNC(0))               c2 (clk, rst, d[2], e2);
    cv_chk #(.B(7),  .M(0),  .FSYNC(0))               c3 (clk, rst, d[3], e3);
    cv_chk #(.B(16), .M(4),  .FSYNC(32), .GAPS(1))    c4 (clk, rst, d[4], e4);

    blk_chk #(.ROWS(4),  .COLS(3),  .FRAMES(5))            k0 (clk, rst, bd[0], f0);
    blk_chk #(.ROWS(8),  .COLS(13), .FRAMES(6), .GAP(1))   k1 (clk, rst, bd[1], f1);
    blk_chk #(.ROWS(32), .COLS(32), .FRAMES(3))            k2 (clk, rst, bd[2], f2);
    blk_chk #(.ROWS(2),  .COLS(1),  .FRAMES(8))            k3 (clk, rst, bd[3], f3);

    initial begin
        repeat (6) @(posedge clk); rst = 0;
        wait (&d && &bd);
        repeat (50) @(posedge clk);
        if ((e0|e1|e2|e3|e4|f0|f1|f2|f3) == 0) $display("TEST PASSED (interleaver: block row-col x4 geometries, conv x5 configs)");
        else $display("TEST FAILED (conv errs %0d %0d %0d %0d %0d, block errs %0d %0d %0d %0d)", e0, e1, e2, e3, e4, f0, f1, f2, f3);
        #1000;
        $finish;
    end
    initial begin #800000000; $display("TIMEOUT d=%b bd=%b", d, bd); $finish; end
endmodule
