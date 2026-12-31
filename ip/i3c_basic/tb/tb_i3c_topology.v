// A populated mixed bus: the controller, four I3C targets on unrelated clocks with
// different trace delays, two legacy I2C targets with 50 ns spike filters, a second
// (legacy I2C) controller that takes turns on the bus, a device that asks to
// Hot-Join and one that asks for the controller role.
//
// SDA is modelled electrically, to the extent a logic simulator can: a low driver wins
// at once, a push-pull high driver wins at once, and a released line rises in 100 ns
// with the open-drain pull-up on, or 1000 ns on the High-Keeper alone. So a phase that
// needs the pull-up and does not switch it on is seen as a line that has not settled.
// Real rise times depend on resistor values and bus capacitance, which are not modelled.
`timescale 1ns/1ps

// Legacy I2C target: 16-byte memory, 50 ns spike filter on SCL and SDA.
module tb_i2c_dev #(parameter [6:0] ADDR = 7'h50) (input wire scl, input wire sda, output reg oe);
    wire scl_f, sda_f;
    assign #50 scl_f = scl;                 // inertial delay: shorter pulses vanish
    assign #50 sda_f = sda;
    initial oe = 0;
    localparam IDLE = 0, ADR = 1, WRACK = 2, WR = 3, RD1 = 4, RD = 5, MACK = 6;
    integer st = IDLE, cnt = 0, bitn = 0, wi = 0, ri = 0, selected = 0;
    reg [7:0] sr, mem [0:15];
    reg nak = 0;
    always @(negedge sda_f) if (scl_f === 1'b1) begin st = ADR; cnt = 0; oe = 0; end   // START
    always @(posedge sda_f) if (scl_f === 1'b1) begin st = IDLE; oe = 0; end           // STOP
    always @(posedge scl_f) begin
        if (st == ADR || st == WR) begin sr = {sr[6:0], sda_f}; cnt = cnt + 1; end
        if (st == MACK) nak = sda_f;
    end
    always @(negedge scl_f) case (st)
        ADR: if (cnt == 8) begin
                 if (sr[7:1] == ADDR) begin
                     oe = 1; selected = selected + 1; wi = 0; ri = 0; st = sr[0] ? RD1 : WRACK;
                 end else st = IDLE;
             end
        WRACK: begin oe = 0; st = WR; cnt = 0; end
        WR: if (cnt == 8) begin oe = 1; mem[wi] = sr; wi = wi + 1; st = WRACK; end
        RD1: begin st = RD; bitn = 7; oe = !mem[ri][7]; end
        RD: if (bitn > 0) begin bitn = bitn - 1; oe = !mem[ri][bitn]; end
            else begin oe = 0; st = MACK; end
        MACK: if (nak) st = IDLE;
              else begin ri = ri + 1; st = RD; bitn = 7; oe = !mem[ri][7]; end
        default: ;
    endcase
endmodule

module tb_i3c_topology;
    localparam N = 4;
    reg clk = 0;
    reg [N-1:0] tclk = 0;
    always #5.000 clk = ~clk;               // 100 MHz controller, SCL 12.5 MHz
    always #3.333 tclk[0] = ~tclk[0];       // 150 MHz
    always #3.012 tclk[1] = ~tclk[1];       // 166 MHz
    always #2.500 tclk[2] = ~tclk[2];       // 200 MHz
    always #2.000 tclk[3] = ~tclk[3];       // 250 MHz
    reg rst = 1, c_rst = 1;
    reg [N-1:0] trst = {N{1'b1}};

    integer errors = 0, checks = 0;
    task check(input ok, input [319:0] what);
        begin
            checks = checks + 1;
            if (!ok) begin errors = errors + 1; $display("ERROR: %0s (t=%t)", what, $time); end
        end
    endtask

    // ---- the bus ----
    wire sda, scl, c_scl, c_o, c_oe, od_pu, e_oe, r_oe;
    wire [N-1:0] t_oe, t_o;
    reg  bscl = 1, b_oe = 0, kill_pu = 0;
    assign scl = c_rst ? bscl : c_scl;      // whoever holds the controller role drives SCL

    // model devices (b_oe, e_oe, r_oe) only ever pull low
    wire drv_lo = (c_oe & ~c_o) | (|(t_oe & ~t_o)) | b_oe | e_oe | r_oe;
    wire drv_hi = (c_oe & c_o) | (|(t_oe & t_o));
    wire pu_on  = od_pu & ~kill_pu;
    reg     sda_r = 1;
    integer charge = 0;                     // 1000 = the released line has reached High
    assign sda = sda_r;
    always @(drv_lo or drv_hi) begin
        if (drv_lo && drv_hi) sda_r = 1'bx;
        else if (drv_lo) begin sda_r = 1'b0; charge = 0; end
        else if (drv_hi) sda_r = 1'b1;
    end
    always #1 if (!drv_lo && !drv_hi && sda_r !== 1'b1) begin
        charge = charge + (pu_on ? 10 : 1);
        if (charge >= 1000) sda_r = 1'b1;
    end

    // ---- controller ----
    reg        cmd_valid = 0, cmd_rnw = 0, cmd_stop = 1, daa_addr_valid = 0;
    reg  [2:0] cmd_type = 0;
    reg  [6:0] cmd_addr = 0, daa_addr = 0;
    reg  [7:0] cmd_ccc = 0, cmd_len = 0;
    wire       cmd_ready, wready, rvalid, done, nack, daa_id_valid, ibi_valid, ibi_dv;
    wire [7:0] rdata, rcount, ibi_data;
    wire [63:0] daa_id;
    wire [6:0] ibi_addr;
    reg  [7:0] wmem [0:31], rmem [0:31];
    integer    wp = 0, rp = 0;

    i3c_controller u_c (
        .clk(clk), .rst(c_rst), .scl_o(c_scl), .sda_i(sda), .sda_o(c_o), .sda_oe(c_oe), .od_pullup_en(od_pu),
        .cmd_valid(cmd_valid), .cmd_ready(cmd_ready), .cmd_type(cmd_type), .cmd_rnw(cmd_rnw),
        .cmd_addr(cmd_addr), .cmd_ccc(cmd_ccc), .cmd_def_en(1'b0), .cmd_def(8'h00), .cmd_len(cmd_len),
        .cmd_stop(cmd_stop), .wvalid(1'b1), .wdata(wmem[wp]), .wready(wready), .rvalid(rvalid),
        .rdata(rdata), .done(done), .nack(nack), .rcount(rcount), .daa_id_valid(daa_id_valid),
        .daa_id(daa_id), .daa_addr_valid(daa_addr_valid), .daa_addr(daa_addr), .daa_reject(),
        .ibi_addr(ibi_addr), .ibi_accept(1'b1), .ibi_has_data(1'b1), .ibi_valid(ibi_valid),
        .ibi_data_valid(ibi_dv), .ibi_data(ibi_data));

    // ---- four I3C targets; target 2 has a static address and cannot interrupt ----
    wire [6:0] da [0:N-1];
    wire [N-1:0] dv, rxv, txr, ibid, perr;
    wire [7:0] rx [0:N-1];
    reg  [N-1:0] req = 0;
    reg  [7:0] txm [0:N*32-1], rxm [0:N*32-1];
    integer    txn [0:N-1], txp [0:N-1], rxn [0:N-1], sent_ibi [0:N-1];
    integer    perrs = 0, legacy_drive = 0;

    genvar g;
    generate for (g = 0; g < N; g = g + 1) begin : tg
        wire scl_d, sda_d;
        assign #(1 + g) scl_d = scl;        // trace delay, 1 to 4 ns
        assign #(1 + g) sda_d = sda;
        i3c_target #(.PID(48'h0123_0000_0000 + 48'h1000 * (g + 1)), .DCR(8'h10 + g),
                     .BCR(g == 2 ? 8'h00 : 8'h06), .STATIC_ADDR(g == 2 ? 7'h2A : 7'h00),
                     .AVAL_CYCLES(g == 0 ? 150 : g == 1 ? 166 : g == 2 ? 200 : 250)) u (
            .clk(tclk[g]), .rst(trst[g]), .scl_i(scl_d), .sda_i(sda_d), .sda_o(t_o[g]), .sda_oe(t_oe[g]),
            .dyn_addr(da[g]), .dyn_valid(dv[g]), .activity(), .rx_valid(rxv[g]), .rx_data(rx[g]),
            .tx_valid(txp[g] < txn[g]), .tx_data(txm[g*32 + txp[g]]), .tx_last(txp[g] == txn[g] - 1),
            .tx_ready(txr[g]), .ibi_req(req[g]), .ibi_mdb({4'hB, 2'b00, g[1:0]}), .ibi_done(ibid[g]), .ibi_nack(),
            .pending_irq(4'h0), .vendor_status(8'h00), .protocol_err(perr[g]), .periph_reset(), .whole_reset());
        always @(posedge tclk[g]) begin
            if (rxv[g]) begin rxm[g*32 + rxn[g]] = rx[g]; rxn[g] = rxn[g] + 1; end
            if (txr[g]) txp[g] <= txp[g] + 1;
            if (ibid[g]) begin req[g] <= 0; sent_ibi[g] = sent_ibi[g] + 1; end
            if (perr[g]) perrs = perrs + 1;
            if (c_rst && !trst[g] && t_oe[g]) legacy_drive = legacy_drive + 1;
        end
    end endgenerate

    // ---- legacy I2C targets ----
    tb_i2c_dev #(.ADDR(7'h50)) u_e (.scl(scl), .sda(sda), .oe(e_oe));
    tb_i2c_dev #(.ADDR(7'h68)) u_r (.scl(scl), .sda(sda), .oe(r_oe));

    // ---- monitors ----
    integer ibis = 0;
    reg [7:0] ibi_log_data [0:255];
    reg [6:0] ibi_log_addr [0:255];
    always @(posedge clk) begin
        if (wready) wp <= wp + 1;
        if (rvalid) begin rmem[rp] <= rdata; rp <= rp + 1; end
        if (ibi_dv) ibi_log_data[ibis] <= ibi_data;
        if (ibi_valid) begin ibi_log_addr[ibis] <= ibi_addr; ibis <= ibis + 1; end
    end
    always @(sda) if (sda === 1'bx && !rst) begin
        #8 if (sda === 1'bx) begin errors = errors + 1; $display("ERROR: SDA contention at %t", $time); end
    end

    // SCL high time of I3C clocks. Above 45 ns (tDIG_H_MIXED max) only START, STOP and
    // the first address after reset are expected; count those separately.
    realtime t_rise = 0, min_high = 1e9;
    integer  short_high = 0, long_high = 0;
    always @(posedge scl) t_rise = $realtime;
    always @(negedge scl) if (!c_rst && t_rise != 0) begin
        if ($realtime - t_rise < min_high) min_high = $realtime - t_rise;
        if ($realtime - t_rise <= 45.0) short_high = short_high + 1; else long_high = long_high + 1;
    end

    // Phase checks, at the edge where the controller raises SCL and samples SDA.
    // u_c.od marks the open-drain bits: header after START, ACK, ENTDAA, interrupt header.
    integer od_bits = 0, od_high = 0, od_unsettled = 0, od_short = 0;
    integer pp_bits = 0, pp_owner = 0, pp_unsettled = 0, init_bits = 0, init_short = 0;
    integer n_hi, j;
    realtime t_fall = 0;
    always @(negedge scl) t_fall = $realtime;
    always @(posedge clk) if (!c_rst && u_c.op == 3'd1 && u_c.t == u_c.low_len) begin
        n_hi = 0;
        for (j = 0; j < N; j = j + 1) n_hi = n_hi + t_oe[j];
        if (u_c.od) begin
            od_bits = od_bits + 1;
            if (drv_hi) od_high = od_high + 1;                          // nobody may drive High
            if (sda !== 1'b0 && sda !== 1'b1) od_unsettled = od_unsettled + 1;
            if (!drv_lo && sda !== 1'b1) od_unsettled = od_unsettled + 1;   // still rising
            if ($realtime - t_fall < 200.0) od_short = od_short + 1;    // tLOW_OD
        end else begin
            pp_bits = pp_bits + 1;
            if (c_oe + n_hi != 1) pp_owner = pp_owner + 1;              // exactly one driver
            if (sda !== 1'b0 && sda !== 1'b1) pp_unsettled = pp_unsettled + 1;
        end
    end
    // the High time belongs to the bit that was sampled when SCL rose
    realtime t_up = 0;
    reg init_bit = 0;
    always @(posedge scl) begin t_up = $realtime; init_bit = !c_rst && u_c.op == 3'd1 && u_c.init_high && u_c.od; end   // data bits, not Sr
    always @(negedge scl) if (init_bit) begin
        init_bit = 0; init_bits = init_bits + 1;
        if ($realtime - t_up < 200.0) init_short = init_short + 1;
    end

    // ---- command helpers ----
    task cmd(input [2:0] ty, input rnw, input [6:0] ad, input [7:0] ccc, input [7:0] len);
        integer k;
        begin
            @(negedge clk);
            while (!cmd_ready) @(negedge clk);
            cmd_type = ty; cmd_rnw = rnw; cmd_addr = ad; cmd_ccc = ccc; cmd_len = len; cmd_valid = 1;
            wp = 0; rp = 0;
            for (k = 0; k < N; k = k + 1) rxn[k] = 0;
            @(negedge clk); cmd_valid = 0;
            while (!done) @(negedge clk);
            repeat (8) @(negedge clk);
        end
    endtask

    integer nid;
    reg [63:0] ids [0:N-1];
    task entdaa(input [6:0] first);          // consecutive addresses from 'first'
        begin
            nid = 0;
            fork
                cmd(3'd2, 0, 7'h00, 8'h00, 8'd0);
                begin : serve
                    forever begin
                        @(negedge clk);
                        if (daa_id_valid && !daa_addr_valid) begin
                            ids[nid] = daa_id; daa_addr = first + nid; nid = nid + 1;
                            repeat (5) @(negedge clk);
                            daa_addr_valid = 1;
                            while (daa_id_valid) @(negedge clk);
                            daa_addr_valid = 0;
                        end
                    end
                end
                begin @(posedge done); disable serve; end
            join
        end
    endtask

    task idle_wait(input integer n); begin repeat (n) @(negedge clk); end endtask

    // one private transfer to target k with fresh data, checked end to end
    integer bad;
    task transfer(input integer k, input rd, input integer len);
        integer j, m;
        begin
            if (rd) begin
                for (j = 0; j < len; j = j + 1) txm[k*32 + j] = $random;
                txn[k] = len; txp[k] = 0;
                cmd(3'd0, 1, da[k], 8'h00, 8'd32);
                if (nack || rcount != len) bad = bad + 1;
                for (j = 0; j < len; j = j + 1) if (rmem[j] !== txm[k*32 + j]) bad = bad + 1;
                for (m = 0; m < N; m = m + 1) if (rxn[m] != 0) bad = bad + 1;
            end else begin
                for (j = 0; j < len; j = j + 1) wmem[j] = $random;
                cmd(3'd0, 0, da[k], 8'h00, len);
                if (nack || rxn[k] != len) bad = bad + 1;
                for (j = 0; j < len; j = j + 1) if (rxm[k*32 + j] !== wmem[j]) bad = bad + 1;
                for (m = 0; m < N; m = m + 1) if (m != k && rxn[m] != 0) bad = bad + 1;
            end
        end
    endtask

    // ---- the second, legacy I2C controller ----
    integer H = 1250;                        // half period: 400 kHz
    task i2c_start; begin b_oe = 1; #H; bscl = 0; #(H/4); end endtask
    task i2c_stop;  begin b_oe = 1; #H; bscl = 1; #H; b_oe = 0; #(2*H); end endtask
    task i2c_bit(input v, output got);
        begin b_oe = !v; #H; bscl = 1; #(H/2); got = sda; #(H/2); bscl = 0; #(H/4); end
    endtask
    task i2c_wr(input [7:0] d, output ack);
        integer k; reg v;
        begin for (k = 7; k >= 0; k = k - 1) i2c_bit(d[k], v); i2c_bit(1'b1, v); ack = !v; end
    endtask
    task i2c_rd(input last, output [7:0] d);
        integer k; reg v;
        begin for (k = 7; k >= 0; k = k - 1) begin i2c_bit(1'b1, v); d[k] = v; end i2c_bit(last, v); end
    endtask
    // write 6 bytes, read them back; 'ok' when every byte and ACK matched
    task i2c_round(input [6:0] ad, output ok);
        integer k; reg a; reg [7:0] d, ref_d [0:5];
        begin
            ref_d[0] = 8'hFC; ref_d[1] = 8'h00; ref_d[2] = 8'hFF;    // FC looks like 7E/W
            for (k = 3; k < 6; k = k + 1) ref_d[k] = $random;
            ok = 1;
            i2c_start; i2c_wr({ad, 1'b0}, a); ok = ok & a;
            for (k = 0; k < 6; k = k + 1) begin i2c_wr(ref_d[k], a); ok = ok & a; end
            i2c_stop;
            i2c_start; i2c_wr({ad, 1'b1}, a); ok = ok & a;
            for (k = 0; k < 6; k = k + 1) begin i2c_rd(k == 5, d); ok = ok & (d === ref_d[k]); end
            i2c_stop;
        end
    endtask

    // ---- a device that pulls SDA low and sends address + W, open drain ----
    // 0x02/W is a Hot-Join request; its own address with W is a controller role request.
    task request(input [6:0] ad, output acked);
        integer k; reg [7:0] w;
        begin
            w = {ad, 1'b0};
            b_oe = 1;
            for (k = 7; k >= 0; k = k - 1) begin @(negedge scl); b_oe = !w[k]; end
            @(negedge scl); b_oe = 0;
            @(posedge scl); acked = (sda === 1'b0);
        end
    endtask

    // ================================ tests ================================
    integer i, k, n0, len, rounds, asked0, asked1, asked3;
    reg ok, acked, ok_all;
    initial begin
        for (i = 0; i < N; i = i + 1) begin txn[i] = 0; txp[i] = 0; rxn[i] = 0; sent_ibi[i] = 0; end
        #100; rst = 0; trst = 4'b1000; c_rst = 0;          // target 3 is not powered yet
        idle_wait(30);

        // ---- bring-up on the mixed bus ----
        cmd(3'd3, 0, 0, 0, 0);
        cmd(3'd1, 0, 7'h00, 8'h06, 0); check(!nack, "RSTDAA");
        wmem[0] = {7'h12, 1'b0}; cmd(3'd1, 0, 7'h2A, 8'h87, 1);
        check(!nack && dv[2] && da[2] == 7'h12, "SETDASA of target 2");
        entdaa(7'h09);
        check(nid == 2 && da[0] == 7'h09 && da[1] == 7'h0A && dv[0] && dv[1] && !dv[3], "ENTDAA of the powered targets");

        // ---- a target that arrives later (no Hot-Join: the controller runs ENTDAA again) ----
        trst[3] = 0; idle_wait(300);
        entdaa(7'h0B);
        check(nid == 1 && dv[3] && da[3] == 7'h0B && da[0] == 7'h09 && da[1] == 7'h0A, "late target added");

        bad = 0;
        for (i = 0; i < N; i = i + 1) begin transfer(i, 0, 5); transfer(i, 1, 5); end
        check(bad == 0, "every target: write and read, nobody else hears");

        cmd(3'd1, 0, 7'h00, 8'h09, 0);  // broadcast reaches all without upsetting anyone
        ok = 1;
        for (i = 0; i < N; i = i + 1) begin
            cmd(3'd1, 1, da[i], 8'h8F, 1); ok = ok & !nack & (rmem[0] == 8'h10 + i);
        end
        check(ok, "GETDCR of every target");

        // ---- three targets interrupt at once; target 2 cannot ----
        idle_wait(300); n0 = ibis; req = 4'b1111; idle_wait(1500);
        check(ibis == n0 + 3 && ibi_log_addr[n0] == 7'h09 && ibi_log_addr[n0+1] == 7'h0A &&
              ibi_log_addr[n0+2] == 7'h0B, "simultaneous IBIs in address order");
        check(ibi_log_data[n0] == 8'hB0 && ibi_log_data[n0+2] == 8'hB3 && sent_ibi[2] == 0, "IBI data; no IBI from target 2");
        req = 0; idle_wait(100);

        // ---- random traffic with interrupts raised along the way ----
        bad = 0; asked0 = sent_ibi[0]; asked1 = sent_ibi[1]; asked3 = sent_ibi[3]; n0 = ibis; rounds = 0;
        for (i = 0; i < 120; i = i + 1) begin
            k = {$random} % N; len = 1 + {$random} % 8;
            if ({$random} % 4 == 0) begin
                ok = {$random} % 2;
                case ({$random} % 3)
                    0: if (!req[0]) begin req[0] = 1; rounds = rounds + 1; end
                    1: if (!req[1]) begin req[1] = 1; rounds = rounds + 1; end
                    2: if (!req[3]) begin req[3] = 1; rounds = rounds + 1; end
                endcase
                if (ok) idle_wait(200);                     // sometimes from an idle bus
            end
            transfer(k, {$random} % 2, len);
        end
        idle_wait(1500);
        check(bad == 0, "120 random transfers correct");
        check(rounds > 10 && ibis == n0 + rounds && req == 0 &&
              (sent_ibi[0] - asked0) + (sent_ibi[1] - asked1) + (sent_ibi[3] - asked3) == rounds,
              "every IBI raised in the traffic is delivered once");

        // ---- requests the basic controller must refuse ----
        idle_wait(300); n0 = ibis;
        request(7'h02, acked); idle_wait(200);
        check(!acked && ibis == n0, "Hot-Join refused");
        idle_wait(300); req[0] = 1;                          // collides with a target's IBI
        request(7'h02, acked); idle_wait(1500);
        check(!acked && ibis == n0 + 1 && ibi_log_addr[n0] == 7'h09 && req == 0, "IBI delivered after losing to Hot-Join");
        idle_wait(300); n0 = ibis;
        request(7'h30, acked); idle_wait(200);
        check(!acked && ibis == n0, "controller role request refused");
        bad = 0; transfer(1, 0, 4); check(bad == 0, "bus good after refused requests");

        // ---- the I2C devices must not have noticed any of that ----
        check(u_e.selected == 0 && u_r.selected == 0, "I2C targets never addressed by I3C traffic");
        check(perrs == 0, "no protocol errors in I3C traffic");

        // ---- the legacy controller takes the bus (ours is held in reset) ----
        c_rst = 1; idle_wait(100);
        for (i = 0; i < N; i = i + 1) rxn[i] = 0;
        ok_all = 1;
        H = 1250; i2c_round(7'h50, ok); ok_all = ok_all & ok;
        i2c_round(7'h68, ok); ok_all = ok_all & ok;
        H = 500;  i2c_round(7'h50, ok); ok_all = ok_all & ok;
        check(ok_all, "I2C write and read back at 400 kHz and 1 MHz");
        check(u_e.selected == 4 && u_r.selected == 2, "only the addressed I2C target answers");
        check(legacy_drive == 0 && perrs == 0 && rxn[0] + rxn[1] + rxn[2] + rxn[3] == 0,
              "I3C targets ignore I2C traffic");

        // ---- and hands it back ----
        c_rst = 0; idle_wait(100);
        bad = 0;
        for (i = 0; i < N; i = i + 1) begin transfer(i, 0, 3); transfer(i, 1, 3); end
        check(bad == 0 && dv == 4'b1111, "targets keep their addresses");
        check(u_e.selected == 4 && u_r.selected == 2, "I2C targets still quiet");

        $display("I3C SCL high: min %0.1f ns, %0d clocks <= 45 ns, %0d longer", min_high, short_high, long_high);
        check(min_high >= 32.0, "SCL high not below tDIG_H_MIXED min");

        // ---- open-drain, push-pull and High-Keeper ----
        $display("SDA phases: %0d open-drain bits, %0d push-pull bits", od_bits, pp_bits);
        check(od_bits > 500 && pp_bits > 500, "both phase types exercised");
        check(od_high == 0, "open-drain: nobody drives SDA High");
        check(od_unsettled == 0, "open-drain: line settled when sampled");
        check(od_short == 0, "open-drain: SCL low at least 200 ns");
        check(pp_owner == 0, "push-pull: exactly one SDA driver");
        check(pp_unsettled == 0, "push-pull: line settled when sampled");
        check(init_bits >= 9 && init_short == 0, "first address after reset: SCL High 200 ns");
        idle_wait(5000);
        check(sda === 1'b1 && !drv_lo && !drv_hi, "idle bus held High, nobody driving");

        // ---- check of the model itself: without the switched pull-up it must complain ----
        kill_pu = 1; n0 = od_unsettled;
        cmd(3'd1, 0, 7'h00, 8'h06, 0);
        check(od_unsettled > n0, "keeper alone is too slow for open-drain");
        kill_pu = 0;

        if (errors == 0) $display("TEST PASSED (%0d checks)", checks);
        else             $display("TEST FAILED: %0d errors", errors);
        $finish;
    end

    initial begin #8_000_000; $display("TIMEOUT"); $finish; end
endmodule
