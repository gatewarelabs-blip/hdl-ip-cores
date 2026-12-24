`timescale 1ns/1ps
// interleaver -> deinterleaver and conv_interleaver -> conv_deinterleaver chains
module tb_deinterleaver;
    reg clk = 0, rst = 1;
    always #5 clk = ~clk;

    // ---- block: 6 x 5, three blocks, random bubbles ----
    localparam R = 6, C = 5, L = R * C, NB = 3;
    reg bv = 0; reg [7:0] bd = 0;
    wire b_rdy, b_idle, ov1, ol1, of1, ov2, of2, ol2, b_rdy2, b_idle2;
    wire [7:0] od1, od2;
    interleaver   #(.DW(8), .ROWS(R), .COLS(C)) bi (clk, rst, b_idle,  bv,  bd,  b_rdy,  ov1, od1, of1, ol1);
    deinterleaver #(.DW(8), .ROWS(R), .COLS(C)) bd_u (clk, rst, b_idle2, ov1, od1, b_rdy2, ov2, od2, of2, ol2);

    reg [7:0] xb [0:NB*L-1];
    integer i, nb_in = 0, nb_out = 0, eb = 0, firsts = 0, lasts = 0;

    // ---- convolutional: B=4, M=3 ----
    localparam B = 4, M = 3, DL = (B - 1) * M * B;
    reg cv = 0, cf = 0; reg [7:0] cd = 0;
    wire cv1, cv2; wire [7:0] cd1, cd2;
    reg [1:0] vq = 0, fq_ = 0;
    conv_interleaver   #(.DW(8), .B(B), .M(M)) ci (clk, rst, cv, cf, cd, cv1, cd1);
    reg cf2a = 0, cf2b = 0;
    conv_deinterleaver #(.DW(8), .B(B), .M(M)) cdi (clk, rst, cv1, cf2b, cd1, cv2, cd2);
    reg [7:0] xc [0:999];
    integer nc_in = 0, nc_out = 0, ec = 0;

    initial begin
        for (i = 0; i < NB*L; i = i + 1) xb[i] = $random;
        for (i = 0; i < 1000; i = i + 1) xc[i] = $random;
        repeat (4) @(posedge clk); rst = 0;
    end

    always @(negedge clk) if (!rst) begin
        if (nb_in < NB*L && b_rdy && (($random & 7) != 0)) begin
            bv = 1; bd = xb[nb_in]; nb_in = nb_in + 1;
        end else bv = 0;
        // conv: continuous stream, in_first on branch 0
        if (nc_in < 1000) begin cv = 1; cd = xc[nc_in]; cf = (nc_in % B == 0); nc_in = nc_in + 1; end
        else cv = 0;
    end
    // conv_interleaver latency is 2 clocks: carry in_first to the deinterleaver side
    always @(posedge clk) begin cf2a <= cf & cv; cf2b <= cf2a; end

    always @(posedge clk) if (ov2) begin
        if (od2 !== xb[nb_out]) eb = eb + 1;
        if (of2) firsts = firsts + 1;
        if (ol2) lasts = lasts + 1;
        nb_out = nb_out + 1;
    end
    always @(posedge clk) if (cv2) begin
        if (nc_out >= DL + 2 && cd2 !== xc[nc_out - DL]) ec = ec + 1;
        nc_out = nc_out + 1;
    end

    initial begin
        wait (nb_out >= NB*L && nc_out >= 1000);
        repeat (3) @(posedge clk);
        if (eb == 0 && ec == 0 && firsts == NB && lasts == NB)
            $display("TEST PASSED (deinterleaver + conv_deinterleaver round trips)");
        else
            $display("TEST FAILED (block errs %0d, conv errs %0d, firsts %0d, lasts %0d)", eb, ec, firsts, lasts);
        $finish;
    end
    initial begin #20000000; $display("TIMEOUT nb=%0d nc=%0d", nb_out, nc_out); $finish; end
endmodule
