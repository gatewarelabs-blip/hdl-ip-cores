// -----------------------------------------------------------------------------
// Testbench for usb_device: a behavioural full-speed HOST written from the
// USB 2.0 specification (its own CRC, NRZI, bit stuffing and receiver - none of
// it shared with the RTL) drives D+/D- of two instances:
//   dut 0 : 48 MHz  (CLKS_PER_BIT = 4),  EP0_MPS = 8
//   dut 1 : 300 MHz (CLKS_PER_BIT = 25), EP0_MPS = 64
// The host bit time is 0.25 % slow for dut 0 and 0.25 % fast for dut 1, and
// D- is skewed 8 ns against D+.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module tb_usb_device;
    real TBIT = 83.542;                  // host bit time, ns (12 MHz -/+ 0.25 %)
    localparam [3:0] P_OUT = 4'h1, P_ACK = 4'h2, P_DATA0 = 4'h3, P_SOF = 4'h5, P_IN = 4'h9,
                     P_NAK = 4'hA, P_DATA1 = 4'hB, P_SETUP = 4'hD, P_STALL = 4'hE;

    reg clk0 = 0, clk1 = 0, rst = 1;
    always #10.4167 clk0 = ~clk0;
    always #1.6667  clk1 = ~clk1;

    integer errors = 0;
    integer sel = 0;                     // device under test
    reg h_drv = 0, h_dp = 1, h_dn = 0;   // host driver

    // ---------------- devices and buses ----------------
    wire [1:0] dp_o, dn_o, oe, pull;
    wire bus0_dp = oe[0] ? dp_o[0] : (h_drv && sel == 0) ? h_dp : pull[0];
    wire #8 bus0_dn = oe[0] ? dn_o[0] : (h_drv && sel == 0) ? h_dn : 1'b0;
    wire bus1_dp = oe[1] ? dp_o[1] : (h_drv && sel == 1) ? h_dp : pull[1];
    wire #8 bus1_dn = oe[1] ? dn_o[1] : (h_drv && sel == 1) ? h_dn : 1'b0;
    wire dp = sel ? bus1_dp : bus0_dp;
    wire dn = sel ? bus1_dn : bus0_dn;
    wire dev_oe = sel ? oe[1] : oe[0];

    wire [1:0] out_valid, out_last, in_ready, configured, suspended, usb_reset, sof;
    wire [7:0] out_data [0:1];
    wire [6:0] address  [0:1];
    wire [10:0] frame   [0:1];
    reg  [1:0] out_ready = 0, in_valid = 0, in_last = 0;
    reg  [7:0] in_data = 0;

    usb_device #(.CLKS_PER_BIT(4), .VID(16'h1234), .PID(16'hABCD), .EP0_MPS(8), .SUSPEND_BITS(400)) dut0 (
        .clk(clk0), .rst(rst), .dp_i(bus0_dp), .dn_i(bus0_dn), .dp_o(dp_o[0]), .dn_o(dn_o[0]), .oe(oe[0]),
        .pullup_en(pull[0]), .out_valid(out_valid[0]), .out_data(out_data[0]), .out_last(out_last[0]),
        .out_ready(out_ready[0]), .in_valid(in_valid[0]), .in_data(in_data), .in_last(in_last[0]),
        .in_ready(in_ready[0]), .configured(configured[0]), .suspended(suspended[0]),
        .usb_reset(usb_reset[0]), .address(address[0]), .frame(frame[0]), .sof(sof[0]));
    usb_device #(.CLKS_PER_BIT(25), .VID(16'h1234), .PID(16'hABCD), .EP0_MPS(64), .SUSPEND_BITS(400)) dut1 (
        .clk(clk1), .rst(rst), .dp_i(bus1_dp), .dn_i(bus1_dn), .dp_o(dp_o[1]), .dn_o(dn_o[1]), .oe(oe[1]),
        .pullup_en(pull[1]), .out_valid(out_valid[1]), .out_data(out_data[1]), .out_last(out_last[1]),
        .out_ready(out_ready[1]), .in_valid(in_valid[1]), .in_data(in_data), .in_last(in_last[1]),
        .in_ready(in_ready[1]), .configured(configured[1]), .suspended(suspended[1]),
        .usb_reset(usb_reset[1]), .address(address[1]), .frame(frame[1]), .sof(sof[1]));

    task fail(input [8*64-1:0] msg);
        begin errors = errors + 1; $display("ERROR (dut %0d, t=%0t): %0s", sel, $time, msg); end
    endtask

    // ---------------- host: CRC, written from the polynomial definitions ----------------
    // x^5+x^2+1 and x^16+x^15+x^2+1, data taken in bus order, remainder sent inverted MSB first.
    function [4:0] h_crc5(input [10:0] d);
        integer i; reg [4:0] r; reg fb;
        begin
            r = 5'h1F;
            for (i = 0; i < 11; i = i + 1) begin
                fb = r[4] ^ d[i]; r = {r[3:0], 1'b0}; if (fb) r = r ^ 5'b00101;
            end
            for (i = 0; i < 5; i = i + 1) h_crc5[i] = ~r[4 - i];
        end
    endfunction

    function [15:0] h_crc16_step(input [15:0] c, input [7:0] d);
        integer i; reg [15:0] r; reg fb;
        begin
            r = c;
            for (i = 0; i < 8; i = i + 1) begin
                fb = r[15] ^ d[i]; r = {r[14:0], 1'b0}; if (fb) r = r ^ 16'h8005;
            end
            h_crc16_step = r;
        end
    endfunction
    function [15:0] h_crc16_wire(input [15:0] c);      // value as sent, low byte first
        integer i;
        for (i = 0; i < 16; i = i + 1) h_crc16_wire[i] = ~c[15 - i];
    endfunction

    // ---------------- host: transmitter ----------------
    reg [7:0] txb [0:1100];
    reg       h_level;
    integer   h_ones;
    real      t_eop_end;
    reg       h_nostuff = 0;             // error injection

    task h_bit(input b);
        begin
            if (!b) begin h_level = ~h_level; h_ones = 0; end else h_ones = h_ones + 1;
            h_dp = h_level; h_dn = ~h_level; #(TBIT);
            if (h_ones == 6 && !h_nostuff) begin
                h_level = ~h_level; h_ones = 0; h_dp = h_level; h_dn = ~h_level; #(TBIT);
            end
        end
    endtask

    task h_send(input integer n);
        integer i, k;
        begin
            h_drv = 1; h_level = 1; h_ones = 0;
            for (k = 0; k < 8; k = k + 1) h_bit(k == 7);                 // SYNC
            for (i = 0; i < n; i = i + 1)
                for (k = 0; k < 8; k = k + 1) h_bit(txb[i][k]);
            h_dp = 0; h_dn = 0; #(2 * TBIT);                             // EOP
            h_dp = 1; h_dn = 0; #(TBIT);
            h_drv = 0; t_eop_end = $realtime - TBIT;                     // SE0 -> J
        end
    endtask

    task h_token(input [3:0] pid, input [6:0] addr, input [3:0] ep, input bad_crc);
        reg [10:0] f; reg [4:0] c;
        begin
            f = {ep, addr}; c = h_crc5(f) ^ (bad_crc ? 5'h04 : 5'h00);
            txb[0] = {~pid, pid}; txb[1] = f[7:0]; txb[2] = {c, f[10:8]};
            h_send(3);
            #(2 * TBIT);
        end
    endtask

    reg [7:0] pay [0:1023];              // payload to send
    task h_data(input [3:0] pid, input integer n, input bad_crc);
        integer i; reg [15:0] c;
        begin
            txb[0] = {~pid, pid}; c = 16'hFFFF;
            for (i = 0; i < n; i = i + 1) begin txb[i + 1] = pay[i]; c = h_crc16_step(c, pay[i]); end
            c = h_crc16_wire(c) ^ (bad_crc ? 16'h0100 : 16'h0000);
            txb[n + 1] = c[7:0]; txb[n + 2] = c[15:8];
            h_send(n + 3);
        end
    endtask

    task h_hs(input [3:0] pid);
        begin #(3 * TBIT); txb[0] = {~pid, pid}; h_send(1); #(4 * TBIT); end
    endtask

    // ---------------- host: receiver ----------------
    reg [7:0] rxb [0:1100];
    reg [3:0] r_pid;                     // 0 = no response
    integer   r_len;                     // payload bytes of a data packet
    real      turn_min = 1000.0, turn_max = 0.0;

    task h_recv;
        integer nbytes, nbit, ones, i, wait_n;
        reg prev, b, done, lv;
        reg [7:0] sh;
        reg [15:0] c;
        real turn;
        begin : rcv
            r_pid = 0; r_len = 0; wait_n = 0;
            while (!(dev_oe && dp === 1'b0 && dn === 1'b1)) begin
                #(TBIT / 16); wait_n = wait_n + 1;
                if (wait_n > 16 * 18) disable rcv;                       // 18 bit times
            end
            turn = ($realtime - t_eop_end) / TBIT;
            if (turn < turn_min) turn_min = turn;
            if (turn > turn_max) turn_max = turn;
            if (turn < 2.0 || turn > 7.5) fail("turnaround outside 2 .. 7.5 bit times");
            // sample mid-bit, re-align on every transition
            prev = 1; ones = 0; nbit = 0; nbytes = -1; done = 0; sh = 0;
            lv = 0; #(TBIT / 2);
            while (!done) begin
                if (dp === 1'b0 && dn === 1'b0) done = 1;
                else begin
                    lv = dp; b = (lv == prev); prev = lv;
                    if (ones == 6) begin
                        if (b) fail("device bit stuffing violation");
                        ones = 0;
                    end else begin
                        ones = b ? ones + 1 : 0;
                        sh = {b, sh[7:1]}; nbit = nbit + 1;
                        if (nbit == 8) begin
                            if (nbytes < 0) begin if (sh !== 8'h80) fail("bad SYNC"); end
                            else rxb[nbytes] = sh;
                            nbytes = nbytes + 1; nbit = 0;
                        end
                    end
                    begin : align
                        integer k;
                        for (k = 0; k < 16; k = k + 1) begin
                            #(TBIT / 16);
                            if (dp !== lv) begin #(TBIT / 2); disable align; end
                        end
                    end
                end
            end
            if (nbit != 0) fail("device packet not a whole number of bytes");
            wait (!dev_oe);
            if (rxb[0][7:4] !== ~rxb[0][3:0]) fail("device PID check bits");
            r_pid = rxb[0][3:0];
            if (r_pid[1:0] == 2'b11) begin
                r_len = nbytes - 3; c = 16'hFFFF;
                for (i = 0; i < r_len; i = i + 1) c = h_crc16_step(c, rxb[1 + i]);
                c = h_crc16_wire(c);
                if (rxb[nbytes - 2] !== c[7:0] || rxb[nbytes - 1] !== c[15:8]) fail("device CRC16");
            end else if (nbytes != 1) fail("handshake length");
            #(2 * TBIT);
        end
    endtask

    // ---------------- host: transactions ----------------
    reg [6:0] addr = 0;

    task setup_txn(input [7:0] bm, input [7:0] breq, input [15:0] wv, input [15:0] wi, input [15:0] wl);
        begin
            pay[0] = bm; pay[1] = breq; pay[2] = wv[7:0]; pay[3] = wv[15:8];
            pay[4] = wi[7:0]; pay[5] = wi[15:8]; pay[6] = wl[7:0]; pay[7] = wl[15:8];
            h_token(P_SETUP, addr, 0, 0); h_data(P_DATA0, 8, 0); h_recv;
            if (r_pid !== P_ACK) fail("SETUP not ACKed");
            #(4 * TBIT);
        end
    endtask

    reg [7:0] desc [0:255];
    integer desc_len;
    reg     stalled;

    task ctl_read(input [7:0] bm, input [7:0] breq, input [15:0] wv, input [15:0] wi, input [15:0] wl, input integer mps);
        reg tog, more; integer i, tries;
        begin
            setup_txn(bm, breq, wv, wi, wl);
            tog = 1; more = 1; desc_len = 0; stalled = 0; tries = 0;
            while (more) begin
                h_token(P_IN, addr, 0, 0); h_recv; tries = tries + 1;
                if (r_pid == P_STALL) begin stalled = 1; more = 0; end
                else if (r_pid == (tog ? P_DATA1 : P_DATA0)) begin
                    h_hs(P_ACK);
                    for (i = 0; i < r_len; i = i + 1) desc[desc_len + i] = rxb[1 + i];
                    desc_len = desc_len + r_len; tog = ~tog;
                    if (r_len < mps || desc_len >= wl) more = 0;
                end else if (r_pid != P_NAK) begin fail("control IN: unexpected response"); more = 0; end
                if (tries > 60) begin fail("control IN never ends"); more = 0; end
            end
            if (!stalled) begin                  // status stage
                h_token(P_OUT, addr, 0, 0); h_data(P_DATA1, 0, 0); h_recv;
                if (r_pid !== P_ACK) fail("status OUT not ACKed");
            end
            #(4 * TBIT);
        end
    endtask

    task ctl_nodata(input [7:0] bm, input [7:0] breq, input [15:0] wv, input [15:0] wi);
        begin
            setup_txn(bm, breq, wv, wi, 0);
            h_token(P_IN, addr, 0, 0); h_recv; stalled = (r_pid == P_STALL);
            if (!stalled) begin
                if (r_pid !== P_DATA1 || r_len != 0) fail("status IN is not an empty DATA1");
                h_hs(P_ACK);
            end
            #(4 * TBIT);
        end
    endtask

    // ---------------- application side ----------------
    reg [7:0] exp_out [0:8191];          // bytes the host expects to come out
    reg       exp_lst [0:8191];
    integer   exp_wr = 0, exp_rd = 0;
    integer   drain = 2;                 // 0 = never, 1 = random, 2 = always

    always @(posedge (sel ? clk1 : clk0)) begin
        if (out_valid[sel] && out_ready[sel]) begin
            if (exp_rd >= exp_wr) fail("unexpected OUT byte");
            else begin
                if (out_data[sel] !== exp_out[exp_rd]) fail("OUT data mismatch");
                if (out_last[sel] !== exp_lst[exp_rd]) fail("out_last mismatch");
                exp_rd = exp_rd + 1;
            end
        end
    end
    always @(negedge (sel ? clk1 : clk0)) begin
        out_ready = 0;
        out_ready[sel] = (drain == 2) || (drain == 1 && ($random % 3 == 0));
    end

    task app_write(input [7:0] d, input last);
        begin
            if (sel) begin @(negedge clk1); end else begin @(negedge clk0); end
            while (!in_ready[sel]) begin if (sel) @(negedge clk1); else @(negedge clk0); end
            in_data = d; in_valid[sel] = 1; in_last[sel] = last;
            if (sel) begin @(negedge clk1); end else begin @(negedge clk0); end
            in_valid = 0; in_last = 0;
        end
    endtask

    // one bulk OUT packet of n bytes; returns the handshake in r_pid
    reg tog_out = 0, tog_in = 0;
    integer seed = 7;
    task bulk_out(input integer n, input integer kind);   // 0 ok, 1 bad CRC, 2 old toggle, 3 bad PID, 4 no stuffing
        integer i;
        begin
            for (i = 0; i < n; i = i + 1) pay[i] = (i % 9 < 4) ? 8'hFF : $random(seed);
            // expectation is queued first: data may drain before the handshake
            if (kind == 0 && expect_accept) begin
                for (i = 0; i < n; i = i + 1) begin
                    exp_out[exp_wr] = pay[i]; exp_lst[exp_wr] = (i == n - 1); exp_wr = exp_wr + 1;
                end
            end
            h_token(P_OUT, addr, 1, 0);
            if (kind == 3) begin                     // corrupted PID check bits
                txb[0] = 8'h42; for (i = 0; i < n; i = i + 1) txb[i + 1] = pay[i];
                h_send(n + 3);
            end else begin
                h_nostuff = (kind == 4);             // missing stuffed bits
                h_data((tog_out ^ (kind == 2)) ? P_DATA1 : P_DATA0, n, kind == 1);
                h_nostuff = 0;
            end
            h_recv;
            if (kind == 0 && r_pid == P_ACK) tog_out = ~tog_out;
            #(4 * TBIT);
        end
    endtask
    reg expect_accept = 1;

    reg [7:0] in_pat [0:1023];
    reg last_acked = 0;
    task bulk_in(input ack);
        begin
            last_acked = ack;
            h_token(P_IN, addr, 1, 0); h_recv;
            if (r_pid[1:0] == 2'b11) begin
                if (r_pid !== (tog_in ? P_DATA1 : P_DATA0)) fail("bulk IN data toggle");
                if (ack) begin h_hs(P_ACK); tog_in = ~tog_in; end
                else #(30 * TBIT);
            end
            #(4 * TBIT);
        end
    endtask

    integer in_off;
    task check_in(input integer n);                       // compare the packet just read
        integer i;
        begin
            if (r_pid[1:0] !== 2'b11) fail("bulk IN: no data");
            else if (r_len != n) begin fail("bulk IN length"); $display("  got %0d want %0d", r_len, n); end
            else for (i = 0; i < n; i = i + 1)
                if (rxb[1 + i] !== in_pat[in_off + i]) fail("bulk IN data");
        end
    endtask

    task bus_reset;
        begin
            h_drv = 1; h_dp = 0; h_dn = 0; #(60 * TBIT);
            if (!usb_reset[sel]) fail("usb_reset not seen");
            h_dp = 1; #(TBIT); h_drv = 0; #(20 * TBIT);
            addr = 0; tog_in = 0; tog_out = 0;
        end
    endtask

    // ---------------- test sequence ----------------
    integer i, j, k, n, mps;
    real t0, t1;

    task run_device(input integer which, input integer ep0mps);
        begin
            sel = which; mps = ep0mps; drain = 2; exp_wr = 0; exp_rd = 0;
            #(20 * TBIT);
            bus_reset;
            // SOF
            txb[0] = {~P_SOF, P_SOF}; txb[1] = 8'h34; txb[2] = {h_crc5(11'h534), 3'h5}; h_send(3); #(4 * TBIT);
            if (frame[sel] !== 11'h534) fail("SOF frame number");

            // enumeration
            ctl_read(8'h80, 6, 16'h0100, 0, 16'd64, mps);
            if (desc_len != 18 || desc[0] != 18 || desc[1] != 1 || desc[7] != mps ||
                {desc[9], desc[8]} != 16'h1234 || {desc[11], desc[10]} != 16'hABCD) fail("device descriptor");
            ctl_nodata(8'h00, 5, 16'd42, 0);
            if (address[sel] !== 7'd42) fail("address not set");
            addr = 42;
            h_token(P_IN, 7'd0, 0, 0); h_recv; if (r_pid != 0) fail("answered the old address");
            ctl_read(8'h80, 6, 16'h0100, 0, 16'd18, mps);
            if (desc_len != 18) fail("device descriptor (18)");
            ctl_read(8'h80, 6, 16'h0200, 0, 16'd9, mps);
            if (desc_len != 9 || desc[2] != 32) fail("config descriptor head");
            ctl_read(8'h80, 6, 16'h0200, 0, 16'd255, mps);
            if (desc_len != 32 || desc[11] != 0 || desc[13] != 2 || desc[20] != 8'h01 || desc[27] != 8'h81 ||
                desc[22] != 64 || desc[29] != 64) fail("config descriptor");
            // bulk endpoints are silent before SET_CONFIGURATION
            h_token(P_IN, addr, 1, 0); h_recv; if (r_pid != 0) fail("EP1 answered while unconfigured");
            ctl_nodata(8'h00, 9, 16'd1, 0);
            if (!configured[sel]) fail("not configured");
            ctl_read(8'h80, 8, 0, 0, 16'd1, mps);
            if (desc_len != 1 || desc[0] != 1) fail("GET_CONFIGURATION");
            ctl_read(8'h80, 0, 0, 0, 16'd2, mps);
            if (desc_len != 2 || desc[0] != 0) fail("GET_STATUS device");
            ctl_read(8'h81, 10, 0, 0, 16'd1, mps);
            if (desc_len != 1 || desc[0] != 0) fail("GET_INTERFACE");

            // errors: no response to bad CRC5, bad CRC16, bad PID, other address
            h_token(P_IN, addr, 0, 1); h_recv; if (r_pid != 0) fail("answered a token with bad CRC5");
            h_token(P_IN, addr + 1, 0, 0); h_recv; if (r_pid != 0) fail("answered another address");
            txb[0] = 8'h68; txb[1] = {1'b0, addr}; txb[2] = 0; h_send(3); h_recv; if (r_pid != 0) fail("answered bad PID");
            expect_accept = 0;
            bulk_out(20, 1); if (r_pid != 0) fail("handshake on bad CRC16");
            expect_accept = 1;
            // unsupported requests stall, the next SETUP clears it
            ctl_read(8'h80, 6, 16'h0300, 0, 16'd4, mps); if (!stalled) fail("string descriptor not stalled");
            ctl_read(8'hC0, 1, 0, 0, 16'd4, mps);        if (!stalled) fail("vendor request not stalled");
            ctl_read(8'h80, 6, 16'h0100, 0, 16'd18, mps); if (stalled || desc_len != 18) fail("stall not cleared");

            // a request with an OUT data stage is not supported: STALL
            setup_txn(8'h00, 9, 16'd1, 0, 16'd4);
            h_token(P_OUT, addr, 0, 0); h_data(P_DATA1, 4, 0); h_recv;
            if (r_pid !== P_STALL) fail("control write with data not stalled");
            #(4 * TBIT);

            // ---- bulk OUT ----
            drain = 1;
            for (j = 0; j < 14; j = j + 1) begin
                case (j) 0: n = 64; 1: n = 1; 2: n = 0; 3: n = 63; default: n = $urandom % 65; endcase
                expect_accept = 1;
                bulk_out(n, 0);
                if (r_pid == P_NAK) begin fail("unexpected NAK"); end
                else if (r_pid != P_ACK) fail("bulk OUT not ACKed");
            end
            // lost ACK: the host repeats the previous toggle; ACKed but discarded
            expect_accept = 0;
            bulk_out(17, 2); if (r_pid != P_ACK) fail("repeated packet not ACKed");
            // consumer stopped: two packets fit (128 byte buffer), the third is NAKed
            #(100 * TBIT); drain = 0; expect_accept = 1;
            bulk_out(64, 0); if (r_pid != P_ACK) fail("fill 1");
            bulk_out(64, 0); if (r_pid != P_ACK) fail("fill 2");
            expect_accept = 0;
            bulk_out(64, 0); if (r_pid != P_NAK) fail("expected NAK when full");
            drain = 2; #(20 * TBIT); expect_accept = 1;
            bulk_out(64, 0); if (r_pid != P_ACK) fail("retry after NAK");
            #(50 * TBIT);
            if (exp_rd != exp_wr) begin fail("OUT bytes missing"); $display("  %0d / %0d", exp_rd, exp_wr); end

            // damaged packets leave nothing behind
            expect_accept = 0;
            bulk_out(30, 3); if (r_pid != 0) fail("handshake on a bad data PID");
            bulk_out(30, 4); if (r_pid != 0) fail("handshake on a stuffing error");
            bulk_out(65, 0); if (r_pid != 0) fail("handshake on an oversized packet");
            if (r_pid == 0) begin expect_accept = 1; bulk_out(5, 0); end
            if (r_pid != P_ACK) fail("OUT after damaged packets");
            #(50 * TBIT);
            if (exp_rd != exp_wr) fail("OUT bytes after damaged packets");

            // ---- bulk IN ----
            bulk_in(1); if (r_pid != P_NAK) fail("expected NAK on empty IN");
            for (i = 0; i < 300; i = i + 1) in_pat[i] = (i % 7 < 3) ? 8'hFF : $random(seed);
            for (i = 0; i < 10; i = i + 1) app_write(in_pat[i], 0);
            bulk_in(1); if (r_pid != P_NAK) fail("short data without in_last must wait");
            app_write(in_pat[10], 1);
            in_off = 0; bulk_in(0); check_in(11);       // ACK lost
            h_token(P_IN, addr, 1, 0); h_recv; check_in(11);     // corrupted ACK
            #(3 * TBIT); txb[0] = 8'h52; h_send(1); #(4 * TBIT);
            bulk_in(1); check_in(11);                   // same data, same toggle
            // exactly one full packet with in_last: followed by a zero-length packet
            for (i = 0; i < 64; i = i + 1) app_write(in_pat[11 + i], i == 63);
            in_off = 11; bulk_in(1); check_in(64);
            bulk_in(1); check_in(0);
            bulk_in(1); if (r_pid != P_NAK) fail("expected NAK after ZLP");
            // two short transfers queued, then a long one written while being read
            for (i = 0; i < 5; i = i + 1) app_write(in_pat[75 + i], i == 4);
            for (i = 0; i < 3; i = i + 1) app_write(in_pat[80 + i], i == 2);
            in_off = 75; bulk_in(1); check_in(5);
            in_off = 80; bulk_in(1); check_in(3);
            fork
                for (i = 0; i < 200; i = i + 1) app_write(in_pat[83 + i], i == 199);
                begin
                    #(10 * TBIT);
                    k = 0;
                    while (k < 200) begin
                        bulk_in(($urandom % 4) != 0);
                        if (r_pid[1:0] == 2'b11) begin
                            in_off = 83 + k; check_in((200 - k > 64) ? 64 : 200 - k);
                            if (last_acked) k = k + r_len;
                        end
                    end
                end
            join

            // ---- halt ----
            ctl_nodata(8'h02, 3, 0, 16'h0081); h_token(P_IN, addr, 1, 0); h_recv;
            if (r_pid != P_STALL) fail("halted IN does not STALL");
            ctl_read(8'h82, 0, 0, 16'h0081, 16'd2, mps); if (desc[0] != 1) fail("halt status");
            ctl_nodata(8'h02, 1, 0, 16'h0081); tog_in = 0;
            app_write(8'h5A, 1); in_pat[0] = 8'h5A; in_off = 0; bulk_in(1); check_in(1);
            ctl_nodata(8'h02, 3, 0, 16'h0001); expect_accept = 0; bulk_out(4, 0);
            if (r_pid != P_STALL) fail("halted OUT does not STALL");
            ctl_nodata(8'h02, 1, 0, 16'h0001); tog_out = 0; expect_accept = 1; bulk_out(4, 0);
            if (r_pid != P_ACK) fail("OUT after CLEAR_FEATURE");

            // ---- throughput: back-to-back 64-byte IN packets ----
            for (i = 0; i < 64; i = i + 1) in_pat[i] = i;
            fork
                for (i = 0; i < 640; i = i + 1) app_write(i % 64, 0);
                begin
                    #(100 * TBIT);
                    t0 = $realtime; in_off = 0;
                    for (j = 0; j < 10; j = j + 1) begin bulk_in(1); check_in(64); end
                    t1 = $realtime;
                end
            join
            $display("dut %0d: bulk IN %0.3f MB/s on the bus (10 x 64 bytes, back to back)", sel, 640.0 / (t1 - t0) * 1000.0);

            // ---- suspend, resume, reset ----
            #(500 * TBIT); if (!suspended[sel]) fail("no suspend");
            h_drv = 1; h_dp = 0; h_dn = 1; #(20 * TBIT); if (suspended[sel]) fail("no resume");
            h_dn = 0; #(2 * TBIT); h_dp = 1; #(TBIT); h_drv = 0; #(10 * TBIT);
            bus_reset;
            if (address[sel] !== 0 || configured[sel]) fail("reset did not clear the address");
            ctl_read(8'h80, 6, 16'h0100, 0, 16'd18, mps); if (desc_len != 18) fail("enumeration after reset");
            $display("dut %0d done: %0d errors so far", sel, errors);
        end
    endtask

    initial begin
        #200 rst = 0;
        run_device(0, 8);
        TBIT = 83.125;
        run_device(1, 64);
        $display("device turnaround: %0.2f .. %0.2f bit times (limit 2 .. 7.5)", turn_min, turn_max);
        if (errors == 0) $display("TEST PASSED"); else $display("TEST FAILED (%0d errors)", errors);
        $finish;
    end

    initial begin #20_000_000; $display("TIMEOUT"); $finish; end
endmodule
