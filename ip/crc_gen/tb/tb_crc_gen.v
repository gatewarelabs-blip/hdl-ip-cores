`timescale 1ns/1ps
module tb_crc_gen;
    reg clk = 0, rst = 1, init = 0, valid = 0;
    always #5 clk = ~clk;
    reg [7:0]  d8 = 0;
    reg [31:0] d32 = 0;
    reg        v32 = 0;

    wire [31:0] crc32;
    wire [15:0] crc16a, crc16c;
    wire [7:0]  crc8;
    wire [31:0] crc32_w;       // 32-bit wide datapath

    crc_gen #(.WIDTH(32), .DW(8), .POLY(32'h04C11DB7), .INIT(32'hFFFFFFFF), .REFLECT(1), .XOROUT(32'hFFFFFFFF))
        u32 (.clk(clk), .rst(rst), .init(init), .valid(valid), .data(d8), .crc(crc32));
    crc_gen #(.WIDTH(16), .DW(8), .POLY(16'h8005), .INIT(16'h0000), .REFLECT(1), .XOROUT(16'h0000))
        u16a (.clk(clk), .rst(rst), .init(init), .valid(valid), .data(d8), .crc(crc16a));
    crc_gen #(.WIDTH(16), .DW(8), .POLY(16'h1021), .INIT(16'hFFFF), .REFLECT(0), .XOROUT(16'h0000))
        u16c (.clk(clk), .rst(rst), .init(init), .valid(valid), .data(d8), .crc(crc16c));
    crc_gen #(.WIDTH(8), .DW(8), .POLY(8'h07), .INIT(8'h00), .REFLECT(0), .XOROUT(8'h00))
        u8 (.clk(clk), .rst(rst), .init(init), .valid(valid), .data(d8), .crc(crc8));
    crc_gen #(.WIDTH(32), .DW(32), .POLY(32'h04C11DB7), .INIT(32'hFFFFFFFF), .REFLECT(1), .XOROUT(32'hFFFFFFFF))
        u32w (.clk(clk), .rst(rst), .init(init), .valid(v32), .data(d32), .crc(crc32_w));

    reg [7:0] msg [0:8];
    integer i, errors = 0;
    reg [31:0] crc32_first8;

    task check32(input [127:0] n, input [31:0] g, input [31:0] e);
        if (g !== e) begin errors = errors + 1; $display("%0s: got %h exp %h", n, g, e); end
    endtask

    initial begin
        msg[0]="1"; msg[1]="2"; msg[2]="3"; msg[3]="4"; msg[4]="5";
        msg[5]="6"; msg[6]="7"; msg[7]="8"; msg[8]="9";
        repeat (3) @(negedge clk); rst = 0;
        @(negedge clk); init = 1; @(negedge clk); init = 0;

        for (i = 0; i < 9; i = i + 1) begin
            d8 = msg[i]; valid = 1; @(negedge clk);
            if (i == 7) crc32_first8 = crc32;       // CRC of "12345678"
        end
        valid = 0; @(negedge clk);
        check32("CRC-32",             crc32,  32'hCBF43926);
        check32("CRC-16/ARC",         crc16a, 32'hBB3D);
        check32("CRC-16/CCITT-FALSE", crc16c, 32'h29B1);
        check32("CRC-8",              crc8,   32'hF4);

        // 32-bit datapath over "12345678" must equal 8-bit result
        init = 1; @(negedge clk); init = 0;
        d32 = 32'h34333231; v32 = 1; @(negedge clk);
        d32 = 32'h38373635;          @(negedge clk);
        v32 = 0;                     @(negedge clk);
        check32("CRC-32 DW=32", crc32_w, crc32_first8);

        // init mid-stream restores seed
        init = 1; @(negedge clk); init = 0; @(negedge clk);
        check32("init value", crc32, 32'h0);

        if (errors == 0) $display("TEST PASSED (crc_gen)");
        else             $display("TEST FAILED (%0d errors)", errors);
        $finish;
    end
endmodule
