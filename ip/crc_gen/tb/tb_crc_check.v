`timescale 1ns/1ps
// crc_check against a software CRC model: good frames (ok = 1), frames with one
// flipped CRC bit and one flipped payload bit (ok = 0), back-to-back frames,
// valid gaps, the "123456789" check value, 8- and 32-bit datapaths.
module crc_chk_one #(
    parameter WIDTH = 32, parameter DW = 8, parameter [WIDTH-1:0] POLY = 32'h04C11DB7,
    parameter [WIDTH-1:0] INIT = 32'hFFFFFFFF, parameter REFLECT = 1, parameter [WIDTH-1:0] XOROUT = 32'hFFFFFFFF,
    parameter SEED = 1
) (input wire clk, input wire rst, output reg done, output reg [31:0] errs);
    reg init = 0, valid = 0, last = 0;
    reg [DW-1:0] data = 0;
    reg [WIDTH-1:0] rx_crc = 0;
    wire dn, ok; wire [WIDTH-1:0] cc;
    crc_check #(.WIDTH(WIDTH), .DW(DW), .POLY(POLY), .INIT(INIT), .REFLECT(REFLECT), .XOROUT(XOROUT))
        dut (clk, rst, init, valid, last, data, rx_crc, dn, ok, cc);

    localparam BPW = DW / 8;
    reg [7:0] frame [0:255];
    integer nbytes;

    // software model, bytewise (works for the 8-bit and 32-bit datapaths: DW only groups bytes)
    function [WIDTH-1:0] sw_crc; input integer n; integer i, b; reg [WIDTH-1:0] s; reg [WIDTH-1:0] rp, t; reg bit_in; begin
        for (i = 0; i < WIDTH; i = i + 1) rp[i] = POLY[WIDTH-1-i];
        s = INIT;
        for (i = 0; i < n; i = i + 1)
            for (b = 0; b < 8; b = b + 1) begin
                if (REFLECT) begin bit_in = frame[i][b]; s = (s >> 1) ^ ((s[0] ^ bit_in) ? rp : 0); end
                else         begin bit_in = frame[i][7-b]; s = (s << 1) ^ ((s[WIDTH-1] ^ bit_in) ? POLY : 0); end
            end
        sw_crc = s ^ XOROUT;
    end endfunction

    integer f, i, j, w, pend_ok, exp_n, got_n, flip;
    reg [WIDTH-1:0] exp_crc;
    reg exp_ok [0:63];
    reg [WIDTH-1:0] exp_val [0:63];
    integer seedv;

    always @(posedge clk) if (dn) begin
        if (got_n < 64) begin
            if (ok !== exp_ok[got_n] || cc !== exp_val[got_n]) begin
                errs = errs + 1;
                if (errs < 5) $display("[W=%0d DW=%0d] frame %0d ok=%b (exp %b) crc=%h (exp %h)", WIDTH, DW, got_n, ok, exp_ok[got_n], cc, exp_val[got_n]);
            end
        end
        got_n = got_n + 1;
    end

    initial begin
        done = 0; errs = 0; got_n = 0; exp_n = 0; seedv = SEED;
        wait (!rst); repeat (3) @(negedge clk);
        for (f = 0; f < 40; f = f + 1) begin
            // frame length: multiple of BPW bytes, 1..24 words ("123456789" frame first for 8-bit)
            if (f == 0 && DW == 8) begin
                nbytes = 9; for (i = 0; i < 9; i = i + 1) frame[i] = 8'h31 + i;
            end else begin
                nbytes = BPW * (1 + ($random(seedv) & 15)); if (nbytes < 0) nbytes = -nbytes;
                nbytes = BPW * (1 + (({$random(seedv)} % 24)));
                for (i = 0; i < nbytes; i = i + 1) frame[i] = $random(seedv);
            end
            if (nbytes % BPW != 0) nbytes = nbytes - (nbytes % BPW);
            exp_crc = sw_crc(nbytes);
            flip = f % 4;            // 0,1: good; 2: flipped CRC bit; 3: flipped payload bit
            rx_crc = exp_crc;
            exp_ok[exp_n] = 1'b1;
            if (flip == 2) begin rx_crc = exp_crc ^ (1 << ({$random(seedv)} % WIDTH)); exp_ok[exp_n] = 1'b0; end
            exp_val[exp_n] = exp_crc;
            if (flip == 3) begin
                j = {$random(seedv)} % nbytes;
                frame[j] = frame[j] ^ 8'h10;        // corrupt AFTER computing the CRC of the clean frame
                exp_ok[exp_n] = 1'b0;
                exp_val[exp_n] = sw_crc(nbytes);    // crc_calc reflects the corrupted data
            end
            exp_n = exp_n + 1;
            for (w = 0; w < nbytes / BPW; w = w + 1) begin
                @(negedge clk);
                // random gaps on every other configuration
                while (SEED[0] && ($random(seedv) & 3) == 0) begin valid = 0; @(negedge clk); end
                valid = 1; last = (w == nbytes / BPW - 1);
                for (i = 0; i < BPW; i = i + 1) data[8*i +: 8] = frame[w*BPW + i];
            end
            @(negedge clk); valid = 0; last = 0;
            if (f % 5 != 0) begin end else repeat (3) @(negedge clk);   // some frames back to back, some separated
        end
        @(negedge clk); valid = 0; last = 0;
        repeat (10) @(posedge clk);
        if (got_n != exp_n) begin errs = errs + 1; $display("[W=%0d DW=%0d] %0d done pulses, expected %0d", WIDTH, DW, got_n, exp_n); end
        done = 1;
    end
endmodule

module tb_crc_check;
    reg clk = 0, rst = 1;
    always #5 clk = ~clk;
    wire [3:0] d; wire [31:0] e0, e1, e2, e3;
    crc_chk_one #(.WIDTH(32), .DW(8),  .SEED(2))                                                              c0 (clk, rst, d[0], e0);
    crc_chk_one #(.WIDTH(32), .DW(32), .SEED(3))                                                              c1 (clk, rst, d[1], e1);
    crc_chk_one #(.WIDTH(16), .DW(8),  .POLY(16'h1021), .INIT(16'hFFFF), .REFLECT(0), .XOROUT(16'h0000), .SEED(5)) c2 (clk, rst, d[2], e2);
    crc_chk_one #(.WIDTH(16), .DW(16), .POLY(16'h8005), .INIT(16'h0000), .REFLECT(1), .XOROUT(16'h0000), .SEED(6)) c3 (clk, rst, d[3], e3);
    initial begin
        repeat (5) @(posedge clk); rst = 0;
        wait (&d);
        if ((e0|e1|e2|e3) == 0) $display("TEST PASSED (crc_check: CRC-32 8/32-bit, CRC-16 CCITT, CRC-16 ARC 16-bit; good + corrupted frames)");
        else $display("TEST FAILED (%0d %0d %0d %0d)", e0, e1, e2, e3);
        $finish;
    end
    initial begin #50000000; $display("TIMEOUT d=%b", d); $finish; end
endmodule
