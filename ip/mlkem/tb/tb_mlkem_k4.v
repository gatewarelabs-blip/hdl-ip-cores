// Testbench of the mlkem core: exact comparison with the reference model (tb/mlkem_ref.py).
`timescale 1ns/1ps
module tb_mlkem_k4;
    localparam integer K    = 4;
    localparam integer KEYW = 96*K + 12;
    localparam integer EKW  = 48*K + 4;
    localparam integer CTW  = K*((K == 4) ? 44 : 40) + ((K == 4) ? 20 : 16);
    localparam integer CASE = 12 + KEYW + 2*CTW + 8;
    localparam integer O_D = 0, O_Z = 4, O_M = 8, O_DK = 12, O_C = 12 + KEYW, O_SS = O_C + CTW,
                       O_BAD = O_SS + 4, O_REJ = O_BAD + CTW;

    mlkem_vec_k4 vec ();

    reg clk = 0, rst = 1, start = 0, host_we = 0;
    reg  [1:0]  op = 0;
    reg  [9:0]  host_addr = 0;
    reg  [63:0] host_wdata = 0;
    wire [63:0] host_rdata;
    wire busy, done, error;
    always #5 clk = ~clk;

    mlkem #(.K(K)) dut (.clk(clk), .rst(rst), .start(start), .op(op), .busy(busy), .done(done), .error(error),
        .host_we(host_we), .host_addr(host_addr), .host_wdata(host_wdata), .host_rdata(host_rdata));

    integer errors = 0, checks = 0, n, base, i;
    integer cyc, c_key, c_enc, c_enc2, c_dec, c_rej;

    task wr(input integer addr, input [63:0] data);
        begin
            @(negedge clk); host_we = 1; host_addr = addr; host_wdata = data;
            @(negedge clk); host_we = 0;
        end
    endtask

    task load(input integer addr, input integer src, input integer len);
        integer w;
        begin for (w = 0; w < len; w = w + 1) wr(addr + w, vec.v[src + w]); end
    endtask

    task zeros(input integer addr, input integer len);
        integer w;
        begin for (w = 0; w < len; w = w + 1) wr(addr + w, 64'h0); end
    endtask

    // compare buffer words with the vector (src >= 0) or with zero (src < 0)
    task expect_at(input integer addr, input integer src, input integer len, input [8*16-1:0] what);
        integer w, bad;
        reg [63:0] want;
        begin
            bad = 0;
            for (w = 0; w < len; w = w + 1) begin
                @(negedge clk); host_addr = addr + w;
                @(negedge clk);
                want = (src < 0) ? 64'h0 : vec.v[src + w];
                if (host_rdata !== want) begin
                    if (bad == 0) $display("  %0s word %0d: got %h, expected %h", what, w, host_rdata, want);
                    bad = bad + 1;
                end
            end
            checks = checks + 1;
            if (bad != 0) errors = errors + 1;
        end
    endtask

    task run(input [1:0] what, input exp_error);
        begin
            @(negedge clk); op = what; start = 1;
            @(negedge clk); start = 0; cyc = 1;
            while (!done) begin @(negedge clk); cyc = cyc + 1; end
            checks = checks + 1;
            if (error !== exp_error) begin $display("  op %0d: error = %b", what, error); errors = errors + 1; end
            expect_at(620, -1, 20, "scratch");
        end
    endtask

    initial begin
        repeat (4) @(negedge clk);
        rst = 0;
        for (n = 0; n < 2; n = n + 1) begin
            base = n * CASE;
            // key generation
            zeros(0, KEYW);
            load(600, base + O_D, 4);
            load(604, base + O_Z, 4);
            run(0, 0); c_key = cyc;
            expect_at(0, base + O_DK, KEYW, "dk");
            // encapsulation: only ek is present
            zeros(0, KEYW);
            load(48*K, base + O_DK + 48*K, EKW);
            load(608, base + O_M, 4);
            run(1, 0); c_enc = cyc;
            expect_at(400, base + O_C, CTW, "c");
            expect_at(612, base + O_SS, 4, "K encaps");
            load(608, base + O_D, 4);                      // another message, same key
            run(1, 0); c_enc2 = cyc;
            // decapsulation, valid and tampered ciphertext
            load(0, base + O_DK, KEYW);
            load(400, base + O_C, CTW);
            run(2, 0); c_dec = cyc;
            expect_at(612, base + O_SS, 4, "K decaps");
            load(400, base + O_BAD, CTW);
            run(2, 0); c_rej = cyc;
            expect_at(612, base + O_REJ, 4, "K rejected");
            expect_at(0, base + O_DK, KEYW, "dk kept");
            checks = checks + 1;
            if (c_dec != c_rej || c_enc != c_enc2) begin
                $display("  cycle count depends on data: decaps %0d / %0d, encaps %0d / %0d", c_dec, c_rej, c_enc, c_enc2);
                errors = errors + 1;
            end
            $display("  K=%0d case %0d cycles: keygen %0d, encaps %0d, decaps %0d", K, n, c_key, c_enc, c_dec);
            // input checks of FIPS 203 section 7
            wr(48*K, vec.v[base + O_DK + 48*K] | 64'hFFF);      // ek coefficient 0 = 4095
            run(1, 1);
            expect_at(612, -1, 4, "K bad ek");
            load(0, base + O_DK, KEYW);
            wr(96*K + 4, vec.v[base + O_DK + 96*K + 4] ^ 64'h1);  // wrong H(ek) in dk
            run(2, 1);
            expect_at(612, -1, 4, "K bad dk");
        end
        if (errors == 0) $display("TEST PASSED (K=%0d, %0d checks)", K, checks);
        else $display("TEST FAILED: %0d of %0d checks", errors, checks);
        $finish;
    end

    initial begin
        #40000000;
        $display("TIMEOUT");
        $finish;
    end
endmodule
