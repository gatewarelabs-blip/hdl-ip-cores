// One controller and two targets on three unrelated clocks, one shared SDA.
`timescale 1ns/1ps
module tb_i3c_basic;
    reg clk = 0, clk_a = 0, clk_b = 0;
    always #4.845 clk   = ~clk;          // 103.2 MHz -> SCL 12.9 MHz
    always #3.650 clk_a = ~clk_a;        // 137 MHz
    always #4.505 clk_b = ~clk_b;        // 111 MHz
    reg rst = 1;

    wire scl, sda, c_o, c_oe, a_o, a_oe, b_o, b_oe, od_pu;
    pullup (sda);
    assign sda = c_oe ? c_o : 1'bz;
    assign sda = a_oe ? a_o : 1'bz;
    assign sda = b_oe ? b_o : 1'bz;

    // ---- controller ----
    reg        cmd_valid = 0, cmd_rnw = 0, cmd_def_en = 0, cmd_stop = 1;
    reg  [2:0] cmd_type = 0;
    reg  [6:0] cmd_addr = 0, daa_addr = 0;
    reg  [7:0] cmd_ccc = 0, cmd_def = 0, cmd_len = 0;
    reg        daa_addr_valid = 0, ibi_accept = 1;
    wire       cmd_ready, wready, rvalid, done, nack, daa_id_valid, daa_reject, ibi_valid, ibi_dv;
    wire [7:0] rdata, rcount, ibi_data;
    wire [63:0] daa_id;
    wire [6:0] ibi_addr;
    reg  [7:0] wmem [0:31], rmem [0:31];
    integer    wp = 0, rp = 0;

    i3c_controller #(.CLK_HZ(103_200_000), .SCL_HZ(12_900_000)) u_ctrl (
        .clk(clk), .rst(rst), .scl_o(scl), .sda_i(sda), .sda_o(c_o), .sda_oe(c_oe), .od_pullup_en(od_pu),
        .cmd_valid(cmd_valid), .cmd_ready(cmd_ready), .cmd_type(cmd_type), .cmd_rnw(cmd_rnw),
        .cmd_addr(cmd_addr), .cmd_ccc(cmd_ccc), .cmd_def_en(cmd_def_en), .cmd_def(cmd_def),
        .cmd_len(cmd_len), .cmd_stop(cmd_stop), .wvalid(1'b1), .wdata(wmem[wp]), .wready(wready),
        .rvalid(rvalid), .rdata(rdata), .done(done), .nack(nack), .rcount(rcount),
        .daa_id_valid(daa_id_valid), .daa_id(daa_id), .daa_addr_valid(daa_addr_valid),
        .daa_addr(daa_addr), .daa_reject(daa_reject), .ibi_addr(ibi_addr), .ibi_accept(ibi_accept),
        .ibi_has_data(1'b1), .ibi_valid(ibi_valid), .ibi_data_valid(ibi_dv), .ibi_data(ibi_data));

    // ---- targets ----
    localparam [47:0] PID_A = 48'h0123_0000_000A, PID_B = 48'h0123_0000_100B;
    reg        a_req = 0, b_req = 0;
    reg  [7:0] a_tx [0:31], b_tx [0:31];
    integer    a_n = 0, a_p = 0, b_n = 0, b_p = 0;
    wire [6:0] a_da, b_da;
    wire       a_dv, b_dv, a_rxv, b_rxv, a_txr, b_txr, a_ibid, b_ibid, a_ibin, b_ibin;
    wire       a_perr, b_perr, a_prst, b_prst, a_wrst, b_wrst;
    wire [7:0] a_rx, b_rx;
    wire [1:0] a_act, b_act;

    i3c_target #(.PID(PID_A), .DCR(8'h44), .AVAL_CYCLES(137), .STALL_CYCLES(20000)) u_a (
        .clk(clk_a), .rst(rst), .scl_i(scl), .sda_i(sda), .sda_o(a_o), .sda_oe(a_oe),
        .dyn_addr(a_da), .dyn_valid(a_dv), .activity(a_act), .rx_valid(a_rxv), .rx_data(a_rx),
        .tx_valid(a_p < a_n), .tx_data(a_tx[a_p]), .tx_last(a_p == a_n - 1), .tx_ready(a_txr),
        .ibi_req(a_req), .ibi_mdb(8'hA5), .ibi_done(a_ibid), .ibi_nack(a_ibin),
        .pending_irq(4'h3), .vendor_status(8'h5A), .protocol_err(a_perr),
        .periph_reset(a_prst), .whole_reset(a_wrst));
    i3c_target #(.PID(PID_B), .DCR(8'h63), .STATIC_ADDR(7'h2A), .AVAL_CYCLES(111)) u_b (
        .clk(clk_b), .rst(rst), .scl_i(scl), .sda_i(sda), .sda_o(b_o), .sda_oe(b_oe),
        .dyn_addr(b_da), .dyn_valid(b_dv), .activity(b_act), .rx_valid(b_rxv), .rx_data(b_rx),
        .tx_valid(b_p < b_n), .tx_data(b_tx[b_p]), .tx_last(b_p == b_n - 1), .tx_ready(b_txr),
        .ibi_req(b_req), .ibi_mdb(8'h3C), .ibi_done(b_ibid), .ibi_nack(b_ibin),
        .pending_irq(4'h0), .vendor_status(8'h00), .protocol_err(b_perr),
        .periph_reset(b_prst), .whole_reset(b_wrst));

    // ---- monitors ----
    integer a_rxn = 0, b_rxn = 0, ibis = 0, nacks_ibi = 0, a_pr = 0, a_wr = 0, errors = 0, checks = 0;
    reg [7:0] a_rxm [0:31], b_rxm [0:31], ibi_log_data [0:15];
    reg [6:0] ibi_log_addr [0:15];
    always @(posedge clk) begin
        if (wready) wp <= wp + 1;
        if (rvalid) begin rmem[rp] <= rdata; rp <= rp + 1; end
        if (ibi_dv) ibi_log_data[ibis] <= ibi_data;
        if (ibi_valid) begin ibi_log_addr[ibis] <= ibi_addr; ibis <= ibis + 1; end
    end
    always @(posedge clk_a) begin
        if (a_rxv) begin a_rxm[a_rxn] <= a_rx; a_rxn <= a_rxn + 1; end
        if (a_txr) a_p <= a_p + 1;
        if (a_ibid) a_req <= 0;
        if (a_ibin) nacks_ibi <= nacks_ibi + 1;
        if (a_prst) a_pr <= a_pr + 1;
        if (a_wrst) a_wr <= a_wr + 1;
    end
    always @(posedge clk_b) begin
        if (b_rxv) begin b_rxm[b_rxn] <= b_rx; b_rxn <= b_rxn + 1; end
        if (b_txr) b_p <= b_p + 1;
        if (b_ibid) b_req <= 0;
    end

    // two drivers disagreeing for more than 8 ns is a bus fight
    always @(sda) if (sda === 1'bx && !rst) begin : fight
        #8 if (sda === 1'bx) begin errors = errors + 1; $display("ERROR: SDA contention at %t", $time); end
    end

    // SCL timing while both edges belong to data bits (HDR/reset patterns keep SCL low)
    realtime t_rise = 0, t_fall = 0, min_per = 1e9, min_high = 1e9, min_low = 1e9;
    always @(posedge scl) if (!rst) begin
        if (t_rise != 0 && $realtime - t_rise < min_per) min_per = $realtime - t_rise;
        if (t_fall != 0 && $realtime - t_fall < min_low) min_low = $realtime - t_fall;
        t_rise = $realtime;
    end
    always @(negedge scl) if (!rst) begin
        if (t_rise != 0 && $realtime - t_rise < min_high) min_high = $realtime - t_rise;
        t_fall = $realtime;
    end

    task check(input ok, input [255:0] what);
        begin
            checks = checks + 1;
            if (!ok) begin errors = errors + 1; $display("ERROR: %0s (t=%t)", what, $time); end
        end
    endtask

    task cmd(input [2:0] ty, input rnw, input [6:0] ad, input [7:0] ccc, input [7:0] len, input stop);
        begin
            @(negedge clk);
            while (!cmd_ready) @(negedge clk);
            cmd_type = ty; cmd_rnw = rnw; cmd_addr = ad; cmd_ccc = ccc; cmd_len = len; cmd_stop = stop;
            cmd_valid = 1; wp = 0; rp = 0; a_rxn = 0; b_rxn = 0;
            @(negedge clk); cmd_valid = 0;
            while (!done) @(negedge clk);
            repeat (8) @(negedge clk);
        end
    endtask
    task priv_wr(input [6:0] ad, input [7:0] len);  cmd(3'd0, 0, ad, 8'h00, len, 1); endtask
    task priv_rd(input [6:0] ad, input [7:0] len);  cmd(3'd0, 1, ad, 8'h00, len, 1); endtask
    task bccc(input [7:0] c, input [7:0] len);      cmd(3'd1, 0, 7'h00, c, len, 1); endtask
    task get(input [7:0] c, input [6:0] ad, input [7:0] len); cmd(3'd1, 1, ad, c, len, 1); endtask
    task set(input [7:0] c, input [6:0] ad, input [7:0] len); cmd(3'd1, 0, ad, c, len, 1); endtask

    // run ENTDAA, handing out the two addresses in order
    reg [63:0] ids [0:1];
    integer    nid;
    task entdaa(input [6:0] first, input [6:0] second);
        begin
            nid = 0;
            fork
                cmd(3'd2, 0, 7'h00, 8'h00, 8'd0, 1);
                begin : serve
                    forever begin
                        @(negedge clk);
                        if (daa_id_valid && !daa_addr_valid) begin
                            ids[nid] = daa_id; daa_addr = nid ? second : first; nid = nid + 1;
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

    task load_a(input integer n, input [7:0] base);
        integer k; begin for (k = 0; k < n; k = k + 1) a_tx[k] = base + k; a_n = n; a_p = 0; end
    endtask
    task load_b(input integer n, input [7:0] base);
        integer k; begin for (k = 0; k < n; k = k + 1) b_tx[k] = base + k; b_n = n; b_p = 0; end
    endtask
    task wait_ibi(input integer n);
        integer k; begin k = 0; while (ibis < n && k < 3000) begin @(negedge clk); k = k + 1; end repeat (150) @(negedge clk); end
    endtask

    integer i, n0;
    initial begin
        for (i = 0; i < 32; i = i + 1) wmem[i] = 8'h90 + 7 * i;
        repeat (20) @(negedge clk); rst = 0; repeat (20) @(negedge clk);

        cmd(3'd3, 0, 0, 0, 0, 1);                       // HDR Exit Pattern
        bccc(8'h06, 0);  check(!nack, "RSTDAA ack");
        wmem[0] = {7'h30, 1'b0};
        set(8'h87, 7'h2A, 1);                           // SETDASA
        check(!nack && b_dv && b_da == 7'h30, "SETDASA");
        entdaa(7'h09, 7'h31);
        check(nid == 1 && ids[0] == {PID_A, 8'h06, 8'h44}, "ENTDAA id of A");
        check(a_dv && a_da == 7'h09 && b_da == 7'h30, "ENTDAA address of A");
        bccc(8'h06, 0);  check(!a_dv && !b_dv, "RSTDAA clears");
        entdaa(7'h09, 7'h30);
        check(nid == 2 && ids[0][63:16] == PID_A && ids[1][63:16] == PID_B, "ENTDAA arbitration order");
        check(a_da == 7'h09 && b_da == 7'h30 && a_dv && b_dv, "ENTDAA two addresses");

        for (i = 0; i < 32; i = i + 1) wmem[i] = 8'h90 + 7 * i;
        priv_wr(7'h09, 5);
        check(!nack && a_rxn == 5 && b_rxn == 0, "write A count");
        for (i = 0; i < 5; i = i + 1) check(a_rxm[i] == wmem[i], "write A data");
        priv_wr(7'h30, 3);
        check(b_rxn == 3 && b_rxm[2] == wmem[2], "write B data");

        load_a(4, 8'hC0); priv_rd(7'h09, 16);
        check(!nack && rcount == 4, "read ended by target");
        for (i = 0; i < 4; i = i + 1) check(rmem[i] == 8'hC0 + i, "read A data");
        load_b(6, 8'h01); priv_rd(7'h30, 3);
        check(rcount == 3 && rmem[0] == 8'h01 && rmem[2] == 8'h03, "read ended by controller");
        priv_wr(7'h30, 2); check(!nack && b_rxn == 2, "bus good after abort");
        a_n = 0; priv_rd(7'h09, 4);  check(nack && rcount == 0, "read with no data is NACKed");
        priv_wr(7'h55, 2);           check(nack, "missing address is NACKed");

        get(8'h8D, 7'h09, 6);
        check(rcount == 6 && {rmem[0], rmem[1], rmem[2], rmem[3], rmem[4], rmem[5]} == PID_A, "GETPID");
        get(8'h8E, 7'h09, 1);  check(rmem[0] == 8'h06, "GETBCR");
        get(8'h8F, 7'h30, 1);  check(rmem[0] == 8'h63, "GETDCR");
        get(8'h90, 7'h09, 2);  check(rcount == 2 && rmem[0] == 8'h5A && rmem[1] == 8'h03, "GETSTATUS");
        get(8'h8B, 7'h09, 2);  check({rmem[0], rmem[1]} == 16'd256, "GETMWL");
        get(8'h8C, 7'h09, 3);  check({rmem[0], rmem[1], rmem[2]} == 24'h010001, "GETMRL");
        get(8'h95, 7'h09, 2);  check(rcount == 2 && rmem[0] == 0 && rmem[1] == 8'h02, "GETCAPS");
        get(8'h86, 7'h09, 1);  check(nack, "unsupported CCC is NACKed");
        cmd_def_en = 1; cmd_def = 8'h82; get(8'h9A, 7'h09, 1); cmd_def_en = 0;
        check(!nack && rcount == 1 && rmem[0] == 8'h81, "RSTACT direct read");

        wmem[0] = 0; wmem[1] = 2; set(8'h8A, 7'h09, 2);           // SETMRL = 2
        load_a(6, 8'h40); priv_rd(7'h09, 16); check(rcount == 2, "SETMRL limits reads");
        wmem[0] = 0; wmem[1] = 3; bccc(8'h09, 2);                 // SETMWL = 3 (broadcast)
        for (i = 0; i < 32; i = i + 1) wmem[i] = 8'h11 * i;
        priv_wr(7'h09, 5); check(a_rxn == 3, "SETMWL limits writes");
        bccc(8'h02, 0); check(a_act == 0, "ENTAS0");
        set(8'h83, 7'h09, 0); check(a_act == 1 && b_act == 0, "ENTAS1 direct");

        wmem[0] = {7'h0B, 1'b0}; set(8'h88, 7'h09, 1);            // SETNEWDA
        check(a_da == 7'h0B, "SETNEWDA");
        priv_wr(7'h0B, 1); check(!nack && a_rxn == 1, "write to new address");

        repeat (300) @(negedge clk);
        n0 = ibis; a_req = 1; wait_ibi(n0 + 1);
        check(ibis == n0 + 1 && ibi_log_addr[n0] == 7'h0B && ibi_log_data[n0] == 8'hA5 && !a_req, "IBI from idle bus");

        for (i = 0; i < 32; i = i + 1) wmem[i] = 8'h90 + 7 * i;
        priv_wr(7'h30, 1);
        n0 = ibis; a_req = 1; b_req = 1; priv_wr(7'h30, 3); wait_ibi(n0 + 2);
        check(ibis == n0 + 2, "two IBIs");
        check(ibi_log_addr[n0] == 7'h0B && ibi_log_addr[n0+1] == 7'h30, "lower address has priority");
        check(ibi_log_data[n0+1] == 8'h3C && !a_req && !b_req, "IBI payload B");
        check(b_rxn == 3 && b_rxm[2] == wmem[2], "write completes around IBIs");

        ibi_accept = 0; n0 = nacks_ibi; i = ibis; a_req = 1;
        while (nacks_ibi == n0) @(negedge clk);
        wmem[0] = 8'h01; set(8'h81, 7'h0B, 1);                    // DISEC (ENINT)
        n0 = nacks_ibi; repeat (600) @(negedge clk);
        check(nacks_ibi == n0 && ibis == i, "DISEC stops requests");
        ibi_accept = 1; wmem[0] = 8'h01; set(8'h80, 7'h0B, 1);    // ENEC
        wait_ibi(i + 1); check(ibis == i + 1 && !a_req, "ENEC re-enables");

        for (i = 0; i < 32; i = i + 1) wmem[i] = 8'h90 + 7 * i;
        bccc(8'h20, 0);                                           // ENTHDR0
        priv_wr(7'h30, 1); check(nack && b_rxn == 0, "targets silent in HDR");
        priv_wr(7'h30, 1); check(!nack && b_rxn == 1, "HDR Exit Pattern recovers");

        force u_ctrl.parity = 1'b0;            // 0x90 needs parity 1
        priv_wr(7'h0B, 1);
        release u_ctrl.parity;
        check(a_rxn == 0, "bad parity byte dropped");
        get(8'h90, 7'h0B, 2); check(rmem[1][5] == 1'b1, "protocol error reported");
        get(8'h90, 7'h0B, 2); check(rmem[1][5] == 1'b0, "protocol error cleared");

        n0 = a_pr; i = a_wr;
        cmd(3'd4, 0, 0, 0, 0, 1); check(a_pr == n0 + 1 && a_wr == i, "reset pattern: peripheral");
        get(8'h90, 7'h0B, 2);
        cmd(3'd4, 0, 0, 0, 0, 1); check(a_pr == n0 + 2 && a_wr == i, "GETSTATUS clears escalation");
        cmd_def = 8'h00; cmd_def_en = 1; cmd(3'd1, 0, 0, 8'h2A, 0, 0); cmd_def_en = 0;
        cmd(3'd4, 0, 0, 0, 0, 1); check(a_pr == n0 + 2 && a_wr == i, "RSTACT 0x00: no reset");
        cmd(3'd4, 0, 0, 0, 0, 1); cmd(3'd4, 0, 0, 0, 0, 1);
        check(a_pr == n0 + 3 && a_wr == i + 1 && !a_dv, "escalation to whole reset");
        wmem[0] = {7'h30, 1'b0};
        bccc(8'h06, 0); bccc(8'h29, 0); check(b_da == 7'h2A && b_dv, "SETAASA");
        entdaa(7'h09, 7'h31); check(nid == 1 && a_da == 7'h09, "rejoin after reset");

        // direct RSTACT write: only the addressed target takes the action
        n0 = a_pr; i = a_wr; cmd_def_en = 1;
        cmd_def = 8'h00; cmd(3'd1, 0, 7'h09, 8'h9A, 0, 0); check(!nack, "RSTACT direct write ACK");
        cmd(3'd4, 0, 0, 0, 0, 1); check(a_pr == n0 && a_wr == i && a_dv, "direct 0x00: no reset");
        cmd_def = 8'h01; cmd(3'd1, 0, 7'h09, 8'h9A, 0, 0);
        cmd(3'd4, 0, 0, 0, 0, 1); check(a_pr == n0 + 1 && a_wr == i && a_dv, "direct 0x01: peripheral");
        cmd_def = 8'h02; cmd(3'd1, 0, 7'h09, 8'h9A, 0, 0);
        cmd(3'd4, 0, 0, 0, 0, 1); check(a_pr == n0 + 1 && a_wr == i + 1 && !a_dv, "direct 0x02: whole reset");
        check(!b_dv, "unaddressed target escalated on its own");
        cmd_def_en = 0;

        $display("SCL: min period %0.1f ns (%0.2f MHz), min high %0.1f ns, min low %0.1f ns",
                 min_per, 1000.0 / min_per, min_high, min_low);
        check(min_per > 77.4 && min_high >= 32.0 && min_low >= 32.0, "SCL timing limits");
        if (errors == 0) $display("TEST PASSED (%0d checks)", checks);
        else             $display("TEST FAILED: %0d errors", errors);
        $finish;
    end

    initial begin #3_000_000; $display("TIMEOUT"); $finish; end
endmodule
