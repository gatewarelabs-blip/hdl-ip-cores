// Error and corner paths.
// Bus 1: the controller and one target, plus a hand-driven controller that can send
//        traffic a correct controller never sends (the controller is held in reset
//        while it drives).
// Bus 2: a controller with IBI_MAX = 4 and a hand-driven target with a long IBI payload.
`timescale 1ns/1ps
module tb_i3c_errors;
    localparam H = 100;                     // half period of the hand-driven SCL, ns
    reg clk = 0, clk_t = 0;
    always #5.000 clk   = ~clk;             // 100 MHz controller
    always #3.650 clk_t = ~clk_t;           // 137 MHz target
    reg rst = 1, c_rst = 1, rst4 = 1;

    integer errors = 0, checks = 0;
    task check(input ok, input [319:0] what);
        begin
            checks = checks + 1;
            if (!ok) begin errors = errors + 1; $display("ERROR: %0s (t=%t)", what, $time); end
        end
    endtask

    // ================================ bus 1 ================================
    wire sda, scl, c_scl, c_o, c_oe, t_o, t_oe;
    reg  bscl = 1, b_oe = 0, inject = 0;
    pullup (sda);
    assign scl = c_rst ? bscl : c_scl;
    assign sda = c_oe ? c_o : 1'bz;
    assign sda = t_oe ? t_o : 1'bz;
    assign sda = (b_oe | inject) ? 1'b0 : 1'bz;      // open drain: only ever pulls low

    reg        cmd_valid = 0, cmd_rnw = 0;
    reg  [2:0] cmd_type = 0;
    reg  [6:0] cmd_addr = 0, daa_addr = 7'h09;
    reg  [7:0] cmd_ccc = 0, cmd_len = 0;
    reg        daa_addr_valid = 0;
    wire       cmd_ready, rvalid, done, nack, daa_id_valid, daa_reject;
    wire [7:0] rdata, rcount;
    wire [63:0] daa_id;

    i3c_controller u_c (
        .clk(clk), .rst(c_rst), .scl_o(c_scl), .sda_i(sda), .sda_o(c_o), .sda_oe(c_oe), .od_pullup_en(),
        .cmd_valid(cmd_valid), .cmd_ready(cmd_ready), .cmd_type(cmd_type), .cmd_rnw(cmd_rnw),
        .cmd_addr(cmd_addr), .cmd_ccc(cmd_ccc), .cmd_def_en(1'b0), .cmd_def(8'h00), .cmd_len(cmd_len),
        .cmd_stop(1'b1), .wvalid(1'b0), .wdata(8'h00), .wready(), .rvalid(rvalid), .rdata(rdata),
        .done(done), .nack(nack), .rcount(rcount), .daa_id_valid(daa_id_valid), .daa_id(daa_id),
        .daa_addr_valid(daa_addr_valid), .daa_addr(daa_addr), .daa_reject(daa_reject), .ibi_addr(),
        .ibi_accept(1'b1), .ibi_has_data(1'b1), .ibi_valid(), .ibi_data_valid(), .ibi_data());

    localparam [47:0] PID = 48'h0123_0000_00E0;
    wire [6:0] da;
    wire       dv, rxv, perr;
    wire [7:0] rx;
    i3c_target #(.PID(PID), .DCR(8'h55), .STATIC_ADDR(7'h2A), .AVAL_CYCLES(137), .STALL_CYCLES(2000)) u_t (
        .clk(clk_t), .rst(rst), .scl_i(scl), .sda_i(sda), .sda_o(t_o), .sda_oe(t_oe),
        .dyn_addr(da), .dyn_valid(dv), .activity(), .rx_valid(rxv), .rx_data(rx),
        .tx_valid(1'b1), .tx_data(8'h00), .tx_last(1'b1), .tx_ready(),
        .ibi_req(1'b0), .ibi_mdb(8'h00), .ibi_done(), .ibi_nack(),
        .pending_irq(4'h0), .vendor_status(8'h00), .protocol_err(perr), .periph_reset(), .whole_reset());

    integer perrs = 0, rxn = 0, rejects = 0, rp = 0;
    reg [7:0] rxm [0:15], rmem [0:15];
    always @(posedge clk_t) begin
        if (perr) perrs <= perrs + 1;
        if (rxv) begin rxm[rxn] <= rx; rxn <= rxn + 1; end
    end
    always @(posedge clk) begin
        if (daa_reject) rejects <= rejects + 1;
        if (rvalid) begin rmem[rp] <= rdata; rp <= rp + 1; end
    end

    // ---- hand-driven controller ----
    task start;                             // from an idle bus
        begin b_oe = 1; #H; bscl = 0; #(H/2); end
    endtask
    task rstart;                            // repeated START, SCL is low
        begin b_oe = 0; #H; bscl = 1; #H; b_oe = 1; #H; bscl = 0; #(H/2); end
    endtask
    task stop;
        begin b_oe = 1; #H; bscl = 1; #H; b_oe = 0; #(2*H); end
    endtask
    task wbit(input v);
        begin b_oe = !v; #H; bscl = 1; #H; bscl = 0; #(H/2); end
    endtask
    task rbit(output v);
        begin b_oe = 0; #H; bscl = 1; v = sda; #H; bscl = 0; #(H/2); end
    endtask
    // ACK bit: hold SDA low as SCL rises, as a real controller does at the hand-over
    task ackbit(output ack);
        begin
            b_oe = 0; #H; bscl = 1; ack = (sda === 1'b0); b_oe = ack; #H; bscl = 0; b_oe = 0; #(H/2);
        end
    endtask
    task header(input [6:0] a, input rnw, output ack);
        integer k;
        begin for (k = 6; k >= 0; k = k - 1) wbit(a[k]); wbit(rnw); ackbit(ack); end
    endtask
    task wbyte(input [7:0] d, input good);   // data plus parity T-bit
        integer k;
        begin for (k = 7; k >= 0; k = k - 1) wbit(d[k]); wbit(good ? ~^d : ^d); end
    endtask
    task rbyte(output [7:0] d, output t);
        integer k; reg v;
        begin for (k = 7; k >= 0; k = k - 1) begin rbit(v); d[k] = v; end rbit(t); end
    endtask
    task hdr_exit_stop;                     // four SDA falls with SCL low, then STOP
        integer k;
        begin
            bscl = 0; #H;
            for (k = 0; k < 4; k = k + 1) begin b_oe = 0; #H; b_oe = 1; #H; end
            stop;
        end
    endtask
    reg ak;
    task bccc_hand(input [7:0] code);       // START 7E/W code STOP
        begin start; header(7'h7E, 0, ak); wbyte(code, 1); stop; end
    endtask
    task probe(output ack);                 // START 7E/W STOP
        begin start; header(7'h7E, 0, ack); stop; end
    endtask

    task cmd(input [2:0] ty, input rnw, input [6:0] ad, input [7:0] ccc, input [7:0] len);
        begin
            @(negedge clk);
            while (!cmd_ready) @(negedge clk);
            cmd_type = ty; cmd_rnw = rnw; cmd_addr = ad; cmd_ccc = ccc; cmd_len = len; cmd_valid = 1; rp = 0;
            @(negedge clk); cmd_valid = 0;
            while (!done) @(negedge clk);
            repeat (8) @(negedge clk);
        end
    endtask

    // ================================ bus 2 ================================
    wire sda4, scl4, c4_o, c4_oe;
    reg  m_oe = 0, m_o = 0;
    pullup (sda4);
    assign sda4 = c4_oe ? c4_o : 1'bz;
    assign sda4 = m_oe ? m_o : 1'bz;
    wire       ibi4_valid, ibi4_dv;
    wire [6:0] ibi4_addr;
    wire [7:0] ibi4_data;

    i3c_controller #(.IBI_MAX(8'd4)) u_c4 (
        .clk(clk), .rst(rst4), .scl_o(scl4), .sda_i(sda4), .sda_o(c4_o), .sda_oe(c4_oe), .od_pullup_en(),
        .cmd_valid(1'b0), .cmd_ready(), .cmd_type(3'd0), .cmd_rnw(1'b0), .cmd_addr(7'h00), .cmd_ccc(8'h00),
        .cmd_def_en(1'b0), .cmd_def(8'h00), .cmd_len(8'h00), .cmd_stop(1'b1), .wvalid(1'b0), .wdata(8'h00),
        .wready(), .rvalid(), .rdata(), .done(), .nack(), .rcount(), .daa_id_valid(), .daa_id(),
        .daa_addr_valid(1'b0), .daa_addr(7'h00), .daa_reject(), .ibi_addr(ibi4_addr), .ibi_accept(1'b1),
        .ibi_has_data(1'b1), .ibi_valid(ibi4_valid), .ibi_data_valid(ibi4_dv), .ibi_data(ibi4_data));

    integer n4 = 0, v4 = 0, stops4 = 0;
    reg [7:0] d4 [0:15];
    always @(posedge clk) begin
        if (ibi4_dv) begin d4[n4] <= ibi4_data; n4 <= n4 + 1; end
        if (ibi4_valid) v4 <= v4 + 1;
    end
    always @(posedge sda4) if (scl4 === 1'b1) stops4 = stops4 + 1;

    // interrupt from address 7'h12 offering 'total' bytes 0x70, 0x71, ...
    task model_ibi(input integer total, output integer aborted);
        integer i, k; reg [7:0] w; reg more, fallen;
        begin
            aborted = 0;
            m_o = 0; m_oe = 1;                              // request
            w = {7'h12, 1'b1};
            for (k = 7; k >= 0; k = k - 1) begin @(negedge scl4); m_o = w[k]; end
            @(negedge scl4); m_oe = 0;                      // ACK bit, controller drives
            @(posedge scl4); if (sda4 === 1'b0) begin m_o = 0; m_oe = 1; end
            more = 1; fallen = 0;
            for (i = 0; more; i = i + 1) begin
                w = 8'h70 + i;
                for (k = 7; k >= 0; k = k - 1) begin
                    if (!(k == 7 && fallen)) @(negedge scl4);
                    m_o = w[k]; m_oe = 1;
                end
                @(negedge scl4); m_o = (i != total - 1);    // T-bit: 1 = more to come
                @(posedge scl4); m_oe = 0;                  // released as SCL rises
                if (i == total - 1) more = 0;
                else begin
                    fork                                    // the controller may end the read here
                        begin @(negedge sda4); if (scl4) begin aborted = 1; more = 0; end end
                        begin @(negedge scl4); fallen = 1; end
                    join_any
                    disable fork;
                end
            end
        end
    endtask

    // ---- bus fights ----
    always @(sda) if (sda === 1'bx && !rst) begin
        #8 if (sda === 1'bx) begin errors = errors + 1; $display("ERROR: bus 1 contention at %t", $time); end
    end
    always @(sda4) if (sda4 === 1'bx && !rst4) begin
        #8 if (sda4 === 1'bx) begin errors = errors + 1; $display("ERROR: bus 2 contention at %t", $time); end
    end

    // ================================ tests ================================
    integer n0, asked, aborted;
    reg [7:0] d;
    reg t;
    initial begin
        #200; rst = 0; #500;
        hdr_exit_stop;

        // ---- TE4: something other than 7E/R after Sr during ENTDAA ----
        n0 = perrs;
        start; header(7'h7E, 0, ak); check(ak, "7E/W acknowledged"); wbyte(8'h07, 1);
        rstart; header(7'h7E, 0, ak); check(!ak && perrs == n0 + 1, "TE4: NACK and flag");
        rstart; header(7'h7E, 0, ak); check(!ak, "TE4: ignores a repeated START");
        stop;
        probe(ak); check(ak, "TE4: STOP recovers");

        // ---- TE1: parity error in a CCC code ----
        n0 = perrs;
        start; header(7'h7E, 0, ak); wbyte(8'h06, 0); stop;
        check(perrs == n0 + 1, "TE1: flag");
        probe(ak); check(!ak, "TE1: silent until HDR Exit");
        hdr_exit_stop;
        probe(ak); check(ak, "TE1: HDR Exit recovers");

        bccc_hand(8'h29);                            // SETAASA
        check(dv && da == 7'h2A, "SETAASA by hand");

        // ---- TE0: restricted or broadcast-read header once an address is held ----
        n0 = perrs;
        start; header(7'h7E, 1, ak); check(!ak && perrs == n0 + 1, "TE0: 7E/R"); stop;
        probe(ak); check(!ak, "TE0: silent until HDR Exit");
        hdr_exit_stop; probe(ak); check(ak, "TE0: HDR Exit recovers");
        start; header(7'h3E, 0, ak); stop; check(perrs == n0 + 2, "TE0: restricted address");
        hdr_exit_stop; probe(ak); check(ak, "TE0: recovers again");

        // ---- TE2: parity error in write data ----
        n0 = perrs; rxn = 0;
        start; header(7'h7E, 0, ak); rstart; header(7'h2A, 0, ak); check(ak, "private write ACK");
        wbyte(8'h11, 1); wbyte(8'h22, 0); wbyte(8'h33, 1);
        rstart; header(7'h2A, 0, ak); wbyte(8'h44, 1); stop;
        check(perrs == n0 + 1 && rxn == 2 && rxm[0] == 8'h11 && rxm[1] == 8'h44, "TE2: waits for Sr");

        // ---- TE5: illegally formatted direct CCC ----
        start; header(7'h7E, 0, ak); wbyte(8'h8E, 1);            // GETBCR
        rstart; header(7'h2A, 0, ak); check(!ak, "TE5: write to a GET is NACKed");
        rstart; header(7'h2A, 1, ak); check(ak, "TE5: CCC kept after the NACK");
        rbyte(d, t); check(d == 8'h06 && !t, "TE5: GETBCR still reads"); stop;
        start; header(7'h7E, 0, ak); wbyte(8'h80, 1);            // ENEC
        rstart; header(7'h2A, 1, ak); check(!ak, "TE5: read of a SET is NACKed"); stop;
        probe(ak); check(ak, "TE5: bus good after");

        // ---- stalled clock during a read (limit 2000 cycles = 14.6 us) ----
        start; header(7'h2A, 1, ak); check(ak, "private read ACK");
        rbit(t); rbit(t); rbit(t);
        #5000;  check(t_oe === 1'b1 && sda === 1'b0, "stall: short pause keeps driving");
        #15000; check(t_oe === 1'b0 && sda === 1'b1, "stall: releases, SCL low");
        stop;
        start; header(7'h2A, 1, ak); rbyte(d, t); stop;
        check(ak && d == 8'h00 && !t, "stall: next read works");
        start; header(7'h2A, 1, ak); rbit(t); b_oe = 0; #H; bscl = 1;
        #20000; check(t_oe === 1'b0 && sda === 1'b1, "stall: releases, SCL high");
        bscl = 0; #H; stop;
        probe(ak); check(ak, "stall: bus good after");

        // ---- TE3 and daa_reject: corrupt the parity bit of the assigned address ----
        bccc_hand(8'h06); check(!dv, "RSTDAA by hand");
        c_rst = 0; repeat (50) @(negedge clk);
        n0 = perrs; asked = 0;
        fork
            cmd(3'd2, 0, 7'h00, 8'h00, 8'd0);
            begin : serve
                forever begin
                    @(negedge clk);
                    if (daa_id_valid && !daa_addr_valid) begin
                        asked = asked + 1;
                        repeat (5) @(negedge clk);
                        daa_addr_valid = 1;
                        while (daa_id_valid) @(negedge clk);
                        daa_addr_valid = 0;
                    end
                end
            end
            begin : fault
                wait (u_c.f == 5'd15 && u_c.n == 7'd8);     // the PAR bit is next
                if (scl) @(negedge scl);
                inject = 1; @(posedge scl); @(negedge scl); inject = 0;
            end
            begin @(posedge done); disable serve; end
        join
        check(rejects == 1, "daa_reject pulses once");
        check(perrs == n0 + 1, "TE3: flag");
        check(asked == 2 && daa_id == {PID, 8'h06, 8'h55}, "TE3: target sends its ID again");
        check(dv && da == 7'h09, "TE3: address taken on the retry");
        cmd(3'd1, 1, 7'h09, 8'h90, 8'd2);
        check(!nack && rcount == 2 && rmem[1][5], "TE3: reported in GETSTATUS");

        // ---- IBI with more than one byte, IBI_MAX = 4 ----
        rst4 = 0; #1000;
        n0 = stops4; model_ibi(2, aborted); #3000;
        check(v4 == 1 && n4 == 2 && d4[0] == 8'h70 && d4[1] == 8'h71, "IBI: target ends after 2 bytes");
        check(!aborted && ibi4_addr == 7'h12 && stops4 > n0 && scl4 && sda4, "IBI: ends with STOP");
        n4 = 0; n0 = stops4; model_ibi(6, aborted); #3000;
        check(v4 == 2 && n4 == 4 && d4[0] == 8'h70 && d4[3] == 8'h73, "IBI: controller stops at IBI_MAX");
        check(aborted == 1 && stops4 > n0 && scl4 && sda4, "IBI: read aborted, then STOP");

        if (errors == 0) $display("TEST PASSED (%0d checks)", checks);
        else             $display("TEST FAILED: %0d errors", errors);
        $finish;
    end

    initial begin #2_000_000; $display("TIMEOUT"); $finish; end
endmodule
