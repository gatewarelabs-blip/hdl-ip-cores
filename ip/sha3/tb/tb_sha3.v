// Testbench for sha3: all six functions, message lengths around every padding boundary, random
// gaps and back-pressure. Expected digests (tb/sha3_vec.v) come from Python's hashlib.
`timescale 1ns/1ps
module tb_sha3_one #(parameter [63:0] ALG = "SHA3-256", parameter OUT = 32, parameter SEL = 1) (
    input wire go, output reg done, output integer errors, output integer messages);
    reg clk = 0;
    always #5 clk = ~clk;
    reg rst = 1, iv = 0, il = 0, ordy = 0;
    reg [63:0] id = 0;
    reg [3:0]  ib = 0;
    wire ir, ov, ol;
    wire [63:0] od;
    wire [3:0]  ob;
    sha3 #(.ALG(ALG), .OUT_BYTES(OUT)) dut (.clk(clk), .rst(rst), .in_valid(iv), .in_ready(ir), .in_data(id),
        .in_last(il), .in_bytes(ib), .out_valid(ov), .out_ready(ordy), .out_data(od), .out_bytes(ob), .out_last(ol));
    sha3_vec v();
    integer m, p, len, nin, i, got, k, cyc = 0, t0;
    reg fin;
    reg [63:0] mask;
    always @(posedge clk) cyc = cyc + 1;
    initial begin
        done = 0; errors = 0; messages = 0;
        wait (go);
        repeat (4) @(negedge clk);
        rst = 0;
        p = v.base[SEL];
        for (m = 0; m < v.count[SEL]; m = m + 1) begin
            len = v.w[p]; p = p + 1;
            nin = (len == 0) ? 1 : (len + 7) / 8;
            t0 = cyc;
            for (i = 0; i < nin; i = i + 1) begin
                @(negedge clk);
                while (($random & 7) == 0) @(negedge clk);
                iv = 1; il = (i == nin - 1);
                ib = il ? len - 8 * i : 4'd8;
                id = (len == 0) ? {$random, $random} : v.w[p + i];     // unused bytes must be ignored
                @(posedge clk);
                while (!ir) @(posedge clk);
                @(negedge clk) iv = 0;
            end
            p = p + (len + 7) / 8;
            got = 0; fin = 0;
            while (!fin) begin
                @(negedge clk) ordy = ($random & 3) != 0;
                @(posedge clk);
                if (ov && ordy) begin
                    mask = (ob == 8) ? 64'hffffffffffffffff : (64'h1 << (8 * ob)) - 1;
                    if ((od & mask) !== (v.w[p + got / 8] & mask) || ob != ((OUT - got > 8) ? 8 : OUT - got)) begin
                        errors = errors + 1;
                        if (errors < 5) $display("%s len %0d: byte %0d: got %h (%0d), want %h", ALG, len, got, od, ob, v.w[p + got/8]);
                    end
                    got = got + ob; fin = ol;
                end
            end
            @(negedge clk) ordy = 0;
            if (got != OUT) begin errors = errors + 1; $display("%s len %0d: %0d output bytes", ALG, len, got); end
            p = p + (OUT + 7) / 8;
            messages = messages + 1;
        end
        done = 1;
    end
endmodule

module tb_sha3;
    reg go = 0;
    wire [5:0] done;
    wire [31:0] e0, e1, e2, e3, e4, e5, n0, n1, n2, n3, n4, n5;
    tb_sha3_one #(.ALG("SHA3-224"), .OUT(28),  .SEL(0)) t0 (.go(go), .done(done[0]), .errors(e0), .messages(n0));
    tb_sha3_one #(.ALG("SHA3-256"), .OUT(32),  .SEL(1)) t1 (.go(go), .done(done[1]), .errors(e1), .messages(n1));
    tb_sha3_one #(.ALG("SHA3-384"), .OUT(48),  .SEL(2)) t2 (.go(go), .done(done[2]), .errors(e2), .messages(n2));
    tb_sha3_one #(.ALG("SHA3-512"), .OUT(64),  .SEL(3)) t3 (.go(go), .done(done[3]), .errors(e3), .messages(n3));
    tb_sha3_one #(.ALG("SHAKE128"), .OUT(200), .SEL(4)) t4 (.go(go), .done(done[4]), .errors(e4), .messages(n4));
    tb_sha3_one #(.ALG("SHAKE256"), .OUT(160), .SEL(5)) t5 (.go(go), .done(done[5]), .errors(e5), .messages(n5));
    initial begin
        #1 go = 1;
        wait (&done);
        if (e0 + e1 + e2 + e3 + e4 + e5 == 0)
            $display("TEST PASSED (%0d messages over 6 functions match hashlib)", n0 + n1 + n2 + n3 + n4 + n5);
        else $display("TEST FAILED (%0d errors)", e0 + e1 + e2 + e3 + e4 + e5);
        $finish;
    end
    initial begin
        #5000000 $display("TIMEOUT / TEST FAILED");
        $finish;
    end
endmodule
