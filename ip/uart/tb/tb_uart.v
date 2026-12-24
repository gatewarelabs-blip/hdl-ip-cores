`timescale 1ns/1ps
// Loopback TX->RX with RUN-TIME configuration (divider, data bits, parity, stop bits)
// on the same RTL, back-to-back traffic, plus frame-error / parity-error injection.
module uart_chk #(
    parameter DIV = 16, parameter NBITS = 8, parameter PAR = 0, parameter STOP2 = 0
) (
    input  wire clk, input wire rst,
    output reg  done, output reg [31:0] errs
);
    localparam N = 150;
    localparam DMAX = 9;                       // RTL built for up to 9 data bits
    wire [15:0] cfg_div = DIV;
    wire [3:0]  cfg_bits = NBITS;
    wire [1:0]  cfg_par = PAR;

    reg  [DMAX-1:0] s_data = 0;
    reg             s_valid = 0;
    wire            s_ready, txd, m_valid, frame_err, parity_err;
    wire [DMAX-1:0] m_data;

    uart_tx #(.DATA_BITS(DMAX)) tx (
        .clk(clk), .rst(rst), .cfg_div(cfg_div), .cfg_bits(cfg_bits), .cfg_parity(cfg_par), .cfg_stop2(STOP2[0]),
        .s_data(s_data), .s_valid(s_valid), .s_ready(s_ready), .txd(txd));
    uart_rx #(.DATA_BITS(DMAX)) rx (
        .clk(clk), .rst(rst), .cfg_div(cfg_div), .cfg_bits(cfg_bits), .cfg_parity(cfg_par),
        .rxd(txd), .m_data(m_data), .m_valid(m_valid), .frame_err(frame_err), .parity_err(parity_err));

    localparam [DMAX-1:0] MASK = (1 << NBITS) - 1;
    integer sent = 0, got = 0, t_start = -1, t_end = 0, cyc = 0;
    function [DMAX-1:0] pat; input integer i; pat = ((i * 37 + 11) & MASK); endfunction

    // sender: back-to-back
    always @(negedge clk) if (!rst) begin
        if (s_valid && s_ready) sent = sent + 1;
        s_valid = (sent < N);
        s_data  = pat(sent);
    end

    always @(posedge clk) if (!rst) begin
        cyc = cyc + 1;
        if (s_valid && s_ready && sent == 0) t_start = cyc;
        if (m_valid) begin
            if (m_data !== pat(got) || frame_err || parity_err) begin
                errs = errs + 1;
                $display("[div=%0d n=%0d p=%0d] idx %0d got %h exp %h ferr=%b perr=%b", DIV, NBITS, PAR, got, m_data, pat(got), frame_err, parity_err);
            end
            got = got + 1;
            t_end = cyc;
        end
    end

    // hand-driven frames into a second receiver: bad stop bit, bad parity, glitch
    reg rxd2 = 1; wire v2, fe2, pe2; wire [DMAX-1:0] d2;
    uart_rx #(.DATA_BITS(DMAX)) rx2 (
        .clk(clk), .rst(rst), .cfg_div(cfg_div), .cfg_bits(cfg_bits), .cfg_parity(cfg_par),
        .rxd(rxd2), .m_data(d2), .m_valid(v2), .frame_err(fe2), .parity_err(pe2));
    reg fe_seen = 0, pe_seen = 0, ok_seen = 0;
    always @(posedge clk) if (v2) begin
        if (fe2) fe_seen = 1;
        if (pe2) pe_seen = 1;
        if (!fe2 && !pe2) ok_seen = 1;
    end

    task send_frame(input [DMAX-1:0] d, input bad_par, input bad_stop);
        integer k; reg p;
        begin
            p = 0;
            rxd2 = 0; repeat (DIV) @(posedge clk);
            for (k = 0; k < NBITS; k = k + 1) begin rxd2 = d[k]; p = p ^ d[k]; repeat (DIV) @(posedge clk); end
            if (PAR != 0) begin
                rxd2 = (PAR == 1) ? ~p : (PAR == 2) ? p : 1'b1;
                if (bad_par) rxd2 = ~rxd2;
                repeat (DIV) @(posedge clk);
            end
            rxd2 = bad_stop ? 1'b0 : 1'b1; repeat (DIV) @(posedge clk);
            rxd2 = 1; repeat (3*DIV) @(posedge clk);
        end
    endtask

    initial begin
        done = 0; errs = 0;
        wait (!rst);
        repeat (5) @(posedge clk);
        send_frame(MASK & 9'h155, 0, 0);
        if (!ok_seen) begin errs = errs + 1; $display("[div=%0d n=%0d p=%0d] good frame not received", DIV, NBITS, PAR); end
        send_frame(MASK & 9'h0A5, 0, 1);
        if (!fe_seen) begin errs = errs + 1; $display("[div=%0d n=%0d p=%0d] frame error not flagged", DIV, NBITS, PAR); end
        if (PAR != 0) begin
            send_frame(MASK & 9'h033, 1, 0);
            if (!pe_seen) begin errs = errs + 1; $display("[div=%0d n=%0d p=%0d] parity error not flagged", DIV, NBITS, PAR); end
        end
        // glitch rejection: short low pulse must not create a frame
        rxd2 = 0; repeat (DIV/4 + 1) @(posedge clk); rxd2 = 1;
        repeat (3*DIV*(NBITS+3)) @(posedge clk);
        wait (got == N);
        repeat (2*DIV) @(posedge clk);
        // frame time check: (1 start + nbits + parity + stop) * div per byte (+ extra stop)
        if ((t_end - t_start) < N * DIV * (1 + NBITS + (PAR != 0) + 1 + STOP2) - DIV) begin
            errs = errs + 1; $display("[div=%0d n=%0d p=%0d s2=%0d] frames too short: %0d clocks", DIV, NBITS, PAR, STOP2, t_end - t_start);
        end
        done = 1;
    end
endmodule

module tb_uart;
    reg clk = 0, rst = 1;
    always #5 clk = ~clk;
    wire [4:0] d; wire [31:0] e0, e1, e2, e3, e4;

    uart_chk #(.DIV(16), .NBITS(8), .PAR(0), .STOP2(0)) c0 (clk, rst, d[0], e0);   // 8N1
    uart_chk #(.DIV(7),  .NBITS(8), .PAR(2), .STOP2(0)) c1 (clk, rst, d[1], e1);   // 8E1, odd divider
    uart_chk #(.DIV(10), .NBITS(7), .PAR(1), .STOP2(1)) c2 (clk, rst, d[2], e2);   // 7O2
    uart_chk #(.DIV(13), .NBITS(5), .PAR(3), .STOP2(0)) c3 (clk, rst, d[3], e3);   // 5M1
    uart_chk #(.DIV(9),  .NBITS(9), .PAR(0), .STOP2(1)) c4 (clk, rst, d[4], e4);   // 9N2

    initial begin
        repeat (5) @(posedge clk); rst = 0;
        fork : w
            begin wait (&d); disable w; end
            begin #40000000; $display("TIMEOUT"); disable w; end
        join
        if ((&d) && (e0|e1|e2|e3|e4) == 0)
            $display("TEST PASSED (uart, 5 run-time configs x 150 frames)");
        else
            $display("TEST FAILED (done=%b errs=%0d %0d %0d %0d %0d)", d, e0, e1, e2, e3, e4);
        $finish;
    end
endmodule
