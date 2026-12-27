`timescale 1ns/1ps
// Checks one full default 640x480 frame pixel by pixel, then small random-enable modes.
module tb_vga_timing;
    reg clk = 0, rst = 1, en = 1;
    always #20 clk = ~clk;
    wire hs, vs, de, ls, fs;
    wire [11:0] x, y;
    vga_timing dut (.clk(clk), .rst(rst), .en(en), .hsync(hs), .vsync(vs), .de(de), .x(x), .y(y),
                    .line_start(ls), .frame_start(fs));
    wire hso, vso, deo;
    wire [31:0] sig;
    wire sig_valid;
    wire [15:0] frames;
    wire [3:0] r, g, b;
    vga_pattern pat (.clk(clk), .en(en), .hsync_i(hs), .vsync_i(vs), .de(de), .x(x), .y(y),
                     .hsync_o(hso), .vsync_o(vso), .de_o(deo), .r(r), .g(g), .b(b));

    vga_signature u_sig (.clk(clk), .rst(rst), .en(en), .de(deo), .vsync(vso), .rgb({r, g, b}),
                         .signature(sig), .valid(sig_valid), .frames(frames));
    integer sigs_seen = 0;
    always @(negedge clk) if (sig_valid) begin
        sigs_seen = sigs_seen + 1;
        check("frame signature (zlib.crc32 of the expected picture)", sig, 32'h0355b682);
    end

    // small mode with positive syncs, random pixel enable
    reg en2 = 0;
    wire hs2, vs2, de2, ls2, fs2;
    wire [11:0] x2, y2;
    vga_timing #(.H_ACTIVE(16), .H_FP(2), .H_SYNC(3), .H_BP(4), .V_ACTIVE(6), .V_FP(1), .V_SYNC(2), .V_BP(3),
                 .HS_POL(1), .VS_POL(1))
    small_m (.clk(clk), .rst(rst), .en(en2), .hsync(hs2), .vsync(vs2), .de(de2), .x(x2), .y(y2),
             .line_start(ls2), .frame_start(fs2));

    integer errors = 0, checks = 0;
    integer h, v, p, p2 = 0, h2, v2, f;
    reg p_de; reg [11:0] p_x, p_y; reg p_hs, p_vs;

    task check(input [255:0] name, input integer got, input integer exp);
        begin
            checks = checks + 1;
            if (got !== exp) begin errors = errors + 1; if (errors < 20) $display("%0s: got %0d exp %0d t=%0t", name, got, exp, $time); end
        end
    endtask

    always @(negedge clk) if (!rst) begin
        if (en2) begin            // outputs below belong to pixel p2
            h2 = p2 % 25; v2 = (p2 / 25) % 12;
            check("s.de", de2, (h2 < 16 && v2 < 6));
            check("s.hs", hs2, (h2 >= 18 && h2 < 21));
            check("s.vs", vs2, (v2 >= 7 && v2 < 9));
            check("s.fs", fs2, (h2 == 0 && v2 == 0));
            if (de2) begin check("s.x", x2, h2); check("s.y", y2, v2); end
            p2 = p2 + 1;
        end
        en2 = $urandom;
    end

    function [11:0] colour(input integer px, input integer py);
        integer bar;
        begin
            bar = px / 80;
            if (px == 0 || px == 639 || py == 0 || py == 479) colour = 12'hFFF;
            else colour = {bar[1] ? 4'h0 : 4'hF, bar[2] ? 4'h0 : 4'hF, bar[0] ? 4'h0 : 4'hF};
        end
    endfunction

    integer de_count = 0, hs_count = 0, vs_count = 0;
    initial begin
        repeat (3) @(negedge clk); rst = 0; @(posedge clk); #1;
        for (p = 0; p < 800 * 525 + 800; p = p + 1) begin
            h = p % 800; v = (p / 800) % 525;
            check("de", de, (h < 640 && v < 480));
            check("hsync", hs, !(h >= 656 && h < 752));
            check("vsync", vs, !(v >= 490 && v < 492));
            check("frame_start", fs, (h == 0 && v == 0));
            check("line_start", ls, (h == 0 && v < 480));
            if (de) begin check("x", x, h); check("y", y, v); end
            if (p > 0) begin
                check("rgb", {r, g, b}, p_de ? colour(p_x, p_y) : 0);
                check("hsync delayed", hso, p_hs); check("vsync delayed", vso, p_vs);
            end
            p_de = de; p_x = x; p_y = y; p_hs = hs; p_vs = vs;
            if (p < 800 * 525) begin de_count = de_count + de; hs_count = hs_count + !hs; vs_count = vs_count + !vs; end
            @(posedge clk); #1;
        end
        check("signatures seen", sigs_seen, 1);
        check("visible pixels", de_count, 640 * 480);
        check("hsync clocks", hs_count, 96 * 525);
        check("vsync clocks", vs_count, 2 * 800);
        if (errors == 0) $display("TEST PASSED (vga_timing, %0d checks)", checks);
        else             $display("TEST FAILED (%0d errors)", errors);
        $finish;
    end
    initial begin #40000000; $display("TIMEOUT"); $finish; end
endmodule
