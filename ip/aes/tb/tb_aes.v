// Testbench for aes_encrypt / aes_decrypt: published and reference-model vectors
// (tb/aes_vec_data.v from tb/aes_ref.py), random input gaps and output back-pressure.
`timescale 1ns/1ps
module tb_aes;
    reg clk = 0;
    always #5 clk = ~clk;
    reg rst = 1;

    aes_vec_data v();

    reg          e_kv = 0, e_sv = 0, e_mr = 0, d_kv = 0, d_sv = 0, d_mr = 0;
    reg  [127:0] e_key, e_sd, d_key, d_sd;
    wire         e_kr, e_sr, e_mv, d_kr, d_sr, d_mv;
    wire [127:0] e_md, d_md;

    aes_encrypt enc (.clk(clk), .rst(rst), .key_valid(e_kv), .key(e_key), .key_ready(e_kr),
                     .s_valid(e_sv), .s_data(e_sd), .s_ready(e_sr), .m_valid(e_mv), .m_data(e_md), .m_ready(e_mr));
    aes_decrypt dec (.clk(clk), .rst(rst), .key_valid(d_kv), .key(d_key), .key_ready(d_kr),
                     .s_valid(d_sv), .s_data(d_sd), .s_ready(d_sr), .m_valid(d_mv), .m_data(d_md), .m_ready(d_mr));

    integer errors = 0, checked = 0;
    integer ei, eo, di, dout;
    reg [127:0] ek, dk;

    // random back-pressure
    always @(negedge clk) begin e_mr <= ($random & 3) != 0; d_mr <= ($random & 3) != 0; end

    always @(posedge clk) begin
        if (!rst && e_mv && e_mr) begin
            if (e_md !== v.ct[eo]) begin errors = errors + 1; $display("enc %0d: %h, expected %h", eo, e_md, v.ct[eo]); end
            eo = eo + 1; checked = checked + 1;
        end
        if (!rst && d_mv && d_mr) begin
            if (d_md !== v.pt[dout]) begin errors = errors + 1; $display("dec %0d: %h, expected %h", dout, d_md, v.pt[dout]); end
            dout = dout + 1; checked = checked + 1;
        end
    end

    initial begin : enc_drive
        eo = 0; ek = 128'bx;
        repeat (4) @(negedge clk);
        wait (!rst);
        for (ei = 0; ei < v.N; ei = ei + 1) begin
            if (ek !== v.key[ei]) begin
                wait (eo == ei);
                @(negedge clk);
                while (!e_kr) @(negedge clk);
                e_kv = 1; e_key = v.key[ei]; ek = v.key[ei];
                @(negedge clk) e_kv = 0;
            end
            repeat ($urandom % 3) @(negedge clk);
            e_sv = 1; e_sd = v.pt[ei];
            @(posedge clk);
            while (!e_sr) @(posedge clk);
            @(negedge clk) e_sv = 0;
        end
    end

    initial begin : dec_drive
        dout = 0; dk = 128'bx;
        wait (!rst);
        for (di = 0; di < v.N; di = di + 1) begin
            if (dk !== v.key[di]) begin
                wait (dout == di);
                @(negedge clk);
                while (!d_kr) @(negedge clk);
                d_kv = 1; d_key = v.key[di]; dk = v.key[di];
                @(negedge clk) d_kv = 0;
            end
            repeat ($urandom % 3) @(negedge clk);
            d_sv = 1; d_sd = v.ct[di];
            @(posedge clk);
            while (!d_sr) @(posedge clk);
            @(negedge clk) d_sv = 0;
        end
    end

    initial begin
        repeat (8) @(negedge clk);
        rst = 0;
        wait (eo == v.N && dout == v.N);
        repeat (20) @(negedge clk);
        if (errors == 0 && checked == 2 * v.N) $display("TEST PASSED (%0d blocks checked)", checked);
        else $display("TEST FAILED (%0d errors)", errors);
        $finish;
    end

    initial begin
        #200000 $display("TIMEOUT / TEST FAILED (enc %0d dec %0d)", eo, dout);
        $finish;
    end
endmodule
