// -----------------------------------------------------------------------------
// usb_device : USB 2.0 full-speed device - control endpoint 0 (enumeration) and
// one bulk OUT + one bulk IN endpoint (EP1), compile-time parameters.
//
//   dp/dn <-> usb_fs_phy <-> usb_packet <-> transaction layer <-> usb_ep0
//                                                            <-> EP1 FIFOs
//
//  Host -> device data leaves on out_* and device -> host data enters on in_*
//  (valid/ready byte streams). clk = CLKS_PER_BIT x 12 MHz.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module usb_device #(
    parameter TARGET = "FPGA",
    parameter CLKS_PER_BIT = 4,          // 4 = 48 MHz, 5 = 60 MHz, 25 = 300 MHz
    parameter [15:0] VID = 16'h0000,     // set your own vendor / product ID
    parameter [15:0] PID = 16'h0000,
    parameter [15:0] BCD_DEVICE = 16'h0100,
    parameter EP0_MPS = 64,              // 8, 16, 32 or 64
    parameter BULK_MPS = 64,             // 8, 16, 32 or 64
    parameter OUT_AW = 7,                // OUT buffer 2**OUT_AW bytes (>= BULK_MPS)
    parameter IN_AW = 7,                 // IN buffer 2**IN_AW bytes (>= BULK_MPS)
    parameter SELF_POWERED = 0,
    parameter MAX_POWER_MA = 100,
    parameter SUSPEND_BITS = 36000       // idle bit times before suspend (3 ms)
) (
    input  wire        clk,
    input  wire        rst,              // synchronous, active high

    // USB pins
    input  wire        dp_i,
    input  wire        dn_i,
    output wire        dp_o,
    output wire        dn_o,
    output wire        oe,
    output reg         pullup_en,        // enable the 1.5 kohm D+ pull-up

    // bulk OUT stream (host -> device)
    output wire        out_valid,
    output wire [7:0]  out_data,
    output wire        out_last,         // last byte of a USB packet
    input  wire        out_ready,

    // bulk IN stream (device -> host)
    input  wire        in_valid,
    input  wire [7:0]  in_data,
    input  wire        in_last,          // end a packet here (short packet / ZLP)
    output wire        in_ready,

    // status
    output wire        configured,
    output reg         suspended,
    output reg         usb_reset,        // high while the host drives reset
    output wire [6:0]  address,
    output reg  [10:0] frame,            // last SOF frame number
    output reg         sof               // pulse per SOF
);
    localparam P_OUT = 4'h1, P_ACK = 4'h2, P_DATA0 = 4'h3, P_SOF = 4'h5, P_IN = 4'h9,
               P_NAK = 4'hA, P_DATA1 = 4'hB, P_SETUP = 4'hD, P_STALL = 4'hE;
    localparam RESET_CLKS = 30 * CLKS_PER_BIT;            // 2.5 us of SE0
    localparam SUSP_CLKS  = SUSPEND_BITS * CLKS_PER_BIT;
    localparam TO_CLKS    = 48 * CLKS_PER_BIT;            // handshake / data timeout
    localparam SW = $clog2(SUSP_CLKS + 1);
    localparam TW = $clog2(TO_CLKS + 1);
    localparam [OUT_AW:0] OUT_NEED = BULK_MPS;
    localparam [IN_AW:0]  IN_FULL  = BULK_MPS;
    localparam [6:0]      BMPS     = BULK_MPS;
    localparam [7:0]      OMPS     = BULK_MPS;

    // ---------------- PHY and packet engine ----------------
    wire       rx_active, rx_valid, rx_error, tx_valid, tx_ready;
    wire [7:0] rx_data, tx_data;
    wire [1:0] linestate;

    usb_fs_phy #(.TARGET(TARGET), .CLKS_PER_BIT(CLKS_PER_BIT)) u_phy (
        .clk(clk), .rst(rst), .dp_i(dp_i), .dn_i(dn_i), .dp_o(dp_o), .dn_o(dn_o), .oe(oe),
        .rx_active(rx_active), .rx_valid(rx_valid), .rx_data(rx_data), .rx_error(rx_error),
        .tx_valid(tx_valid), .tx_data(tx_data), .tx_ready(tx_ready), .linestate(linestate));

    wire        pkt_done, pkt_ok, d_valid, pl_ready, tx_busy;
    wire [3:0]  pkt_pid;
    wire [10:0] pkt_field;
    wire [7:0]  d_data;
    reg         tx_start;
    reg  [3:0]  tx_pid;
    reg         src_ep1;                  // payload source of the packet being sent
    wire        pl_valid;
    wire [7:0]  pl_data;

    usb_packet #(.TARGET(TARGET)) u_pkt (
        .clk(clk), .rst(rst), .rx_active(rx_active), .rx_valid(rx_valid), .rx_data(rx_data),
        .rx_error(rx_error), .tx_valid(tx_valid), .tx_data(tx_data), .tx_ready(tx_ready),
        .pkt_done(pkt_done), .pkt_ok(pkt_ok), .pkt_pid(pkt_pid), .pkt_field(pkt_field),
        .d_valid(d_valid), .d_data(d_data), .tx_start(tx_start), .tx_pid(tx_pid),
        .pl_valid(pl_valid), .pl_data(pl_data), .pl_ready(pl_ready), .tx_busy(tx_busy));

    // ---------------- bus reset / suspend ----------------
    reg [SW-1:0] se0_cnt, idle_cnt;
    always @(posedge clk) begin
        if (rst) begin
            se0_cnt <= 0; idle_cnt <= 0; usb_reset <= 0; suspended <= 0; pullup_en <= 0;
        end else begin
            pullup_en <= 1'b1;
            if (linestate != 2'b00 || oe) begin se0_cnt <= 0; usb_reset <= 1'b0; end
            else if (se0_cnt == RESET_CLKS) usb_reset <= 1'b1;
            else se0_cnt <= se0_cnt + 1'b1;

            if (linestate != 2'b01 || oe) begin idle_cnt <= 0; suspended <= 1'b0; end
            else if (idle_cnt == SUSP_CLKS) suspended <= 1'b1;
            else idle_cnt <= idle_cnt + 1'b1;
        end
    end
    wire brst = rst | usb_reset;

    // ---------------- endpoint 0 ----------------
    reg         setup_valid, ep0_in_start, ep0_in_ack, ep0_out_status;
    reg  [63:0] setup;
    wire        ep0_stall, ep0_in_ready, ep0_toggle, ep0_pl_valid;
    wire [7:0]  ep0_pl_data;
    wire        set_halt_in, set_halt_out, clr_halt_in, clr_halt_out;
    reg         halt_in, halt_out;

    usb_ep0 #(.TARGET(TARGET), .VID(VID), .PID(PID), .BCD_DEVICE(BCD_DEVICE), .EP0_MPS(EP0_MPS),
              .BULK_MPS(BULK_MPS), .SELF_POWERED(SELF_POWERED), .MAX_POWER_MA(MAX_POWER_MA)) u_ep0 (
        .clk(clk), .rst(brst), .setup_valid(setup_valid), .setup(setup), .in_start(ep0_in_start),
        .in_ack(ep0_in_ack), .halt_in(halt_in), .halt_out(halt_out), .stall(ep0_stall),
        .in_ready(ep0_in_ready), .in_toggle(ep0_toggle), .pl_valid(ep0_pl_valid), .pl_data(ep0_pl_data),
        .pl_ready(pl_ready && !src_ep1), .out_status(ep0_out_status), .address(address),
        .configured(configured), .set_halt_in(set_halt_in), .set_halt_out(set_halt_out),
        .clr_halt_in(clr_halt_in), .clr_halt_out(clr_halt_out));

    // ---------------- EP1 buffers ----------------
    // OUT: one byte is held back so that the last one can be flagged.
    reg  [7:0]       hold;
    reg              held;
    reg  [7:0]       rxcnt;                // payload bytes of the current data packet
    reg              of_wr, of_last, of_commit, of_rollback;
    reg  [7:0]       of_din;
    wire [OUT_AW:0]  of_space, of_level;
    wire [8:0]       of_q;

    usb_pkt_fifo #(.TARGET(TARGET), .DW(9), .AW(OUT_AW)) u_out (
        .clk(clk), .rst(brst), .wr_en(of_wr), .din({of_last, of_din}), .wr_commit(of_commit),
        .wr_rollback(of_rollback), .space(of_space), .rd_en(out_ready), .dout(of_q), .rd_valid(out_valid),
        .rd_commit(1'b1), .rd_rollback(1'b0), .level(of_level));
    assign out_data = of_q[7:0];
    assign out_last = of_q[8];

    // IN
    wire [IN_AW:0] if_space, if_level;
    wire [8:0]     if_q;
    wire           if_rv;
    reg            if_commit, if_rollback;
    reg  [IN_AW:0] lasts;                  // in_last markers waiting in the buffer
    reg            zlp_pend;
    reg  [6:0]     txcnt;                  // bytes consumed by the current packet
    reg            tx_saw_last, sending_zlp;

    assign in_ready = (if_space != 0) && !brst;
    wire if_take = src_ep1 && pl_valid && pl_ready;

    usb_pkt_fifo #(.TARGET(TARGET), .DW(9), .AW(IN_AW)) u_in (
        .clk(clk), .rst(brst), .wr_en(in_valid && in_ready), .din({in_last, in_data}), .wr_commit(1'b1),
        .wr_rollback(1'b0), .space(if_space), .rd_en(if_take), .dout(if_q), .rd_valid(if_rv),
        .rd_commit(if_commit), .rd_rollback(if_rollback), .level(if_level));

    wire ep1_pl_valid = if_rv && !sending_zlp && !tx_saw_last && txcnt != BMPS;
    assign pl_valid = src_ep1 ? ep1_pl_valid : ep0_pl_valid;
    assign pl_data  = src_ep1 ? if_q[7:0] : ep0_pl_data;
    wire in_have = zlp_pend || lasts != 0 || if_level >= IN_FULL;

    // ---------------- transactions ----------------
    localparam S_IDLE = 2'd0, S_DATA = 2'd1, S_HSK = 2'd2;
    reg [1:0]    st;
    reg          is_setup, ep1;            // of the transaction in progress
    reg          room;                     // OUT buffer had space at token time
    reg          tg_in, tg_out;            // bulk data toggles
    reg [TW-1:0] to;

    wire for_me = pkt_done && pkt_ok && pkt_field[6:0] == address;
    wire [3:0] endp = pkt_field[10:7];
    wire is_token = pkt_pid == P_OUT || pkt_pid == P_IN || pkt_pid == P_SETUP;

    always @(posedge clk) begin
        tx_start <= 0; setup_valid <= 0; ep0_in_start <= 0; ep0_in_ack <= 0; ep0_out_status <= 0;
        of_wr <= 0; of_commit <= 0; of_rollback <= 0; if_commit <= 0; if_rollback <= 0; sof <= 0;
        if (brst) begin
            st <= S_IDLE; is_setup <= 0; ep1 <= 0; room <= 0; tg_in <= 0; tg_out <= 0; to <= 0;
            halt_in <= 0; halt_out <= 0; tx_pid <= 0; src_ep1 <= 0; setup <= 0; hold <= 0; held <= 0;
            rxcnt <= 0; of_last <= 0; of_din <= 0; lasts <= 0; zlp_pend <= 0; txcnt <= 0;
            tx_saw_last <= 0; sending_zlp <= 0;
            if (rst) frame <= 0;
        end else begin
            if (set_halt_in) halt_in <= 1'b1;
            if (set_halt_out) halt_out <= 1'b1;
            if (clr_halt_in) begin halt_in <= 0; tg_in <= 0; end
            if (clr_halt_out) begin halt_out <= 0; tg_out <= 0; end

            if (in_valid && in_ready && in_last) lasts <= lasts + 1'b1;
            if (if_take) begin
                txcnt <= txcnt + 1'b1;
                if (if_q[8]) tx_saw_last <= 1'b1;
            end

            // timeout while waiting for the host
            if (st == S_IDLE || rx_active || tx_busy || oe) to <= 0;
            else if (to == TO_CLKS) begin
                st <= S_IDLE; of_rollback <= 1'b1;
                if (st == S_HSK && ep1) if_rollback <= 1'b1;
            end else to <= to + 1'b1;

            // payload of an OUT / SETUP data packet
            if (d_valid && st == S_DATA) begin
                if (rxcnt != 8'hFF) rxcnt <= rxcnt + 1'b1;
                if (is_setup) setup <= {d_data, setup[63:8]};
                if (ep1) begin
                    if (held && room) begin of_wr <= 1'b1; of_din <= hold; of_last <= 1'b0; end
                    hold <= d_data; held <= 1'b1;
                end
            end

            if (pkt_done) begin
                st <= S_IDLE;
                if (pkt_ok && pkt_pid == P_SOF) begin frame <= pkt_field; sof <= 1'b1; end

                // ---- a new token ends whatever was in progress ----
                if (is_token || pkt_pid == P_SOF) begin
                    if (st == S_DATA) of_rollback <= 1'b1;
                    if (st == S_HSK && ep1) if_rollback <= 1'b1;
                end

                if (for_me && is_token && (endp == 0 || (endp == 1 && configured && pkt_pid != P_SETUP))) begin
                    ep1 <= endp[0];
                    is_setup <= (pkt_pid == P_SETUP);
                    held <= 1'b0; rxcnt <= 0;
                    room <= (of_space >= OUT_NEED);
                    if (pkt_pid != P_IN) begin
                        st <= S_DATA;
                    end else if (endp == 0) begin
                        src_ep1 <= 1'b0; tx_start <= 1'b1;
                        if (ep0_stall) tx_pid <= P_STALL;
                        else if (!ep0_in_ready) tx_pid <= P_NAK;
                        else begin
                            tx_pid <= ep0_toggle ? P_DATA1 : P_DATA0;
                            ep0_in_start <= 1'b1; st <= S_HSK;
                        end
                    end else begin
                        src_ep1 <= 1'b1; tx_start <= 1'b1;
                        if (halt_in) tx_pid <= P_STALL;
                        else if (!in_have) tx_pid <= P_NAK;
                        else begin
                            tx_pid <= tg_in ? P_DATA1 : P_DATA0;
                            txcnt <= 0; tx_saw_last <= 0; st <= S_HSK;
                            sending_zlp <= zlp_pend;
                        end
                    end
                end

                // ---- data packet of an OUT / SETUP transaction ----
                if (st == S_DATA && pkt_pid[1:0] == 2'b11) begin
                    if (!pkt_ok) of_rollback <= 1'b1;            // no handshake: host retries
                    else if (is_setup) begin
                        if (rxcnt == 8'd8 && pkt_pid == P_DATA0) begin
                            setup_valid <= 1'b1; tx_start <= 1'b1; tx_pid <= P_ACK; src_ep1 <= 0;
                        end
                    end else if (!ep1) begin
                        tx_start <= 1'b1; src_ep1 <= 0;
                        tx_pid <= ep0_stall ? P_STALL : P_ACK;
                        if (!ep0_stall) ep0_out_status <= 1'b1;
                    end else if (rxcnt > OMPS) begin
                        of_rollback <= 1'b1;                     // babble
                    end else begin
                        tx_start <= 1'b1; src_ep1 <= 1'b1;
                        if (halt_out) begin tx_pid <= P_STALL; of_rollback <= 1'b1; end
                        else if ((pkt_pid == P_DATA1) != tg_out) begin
                            tx_pid <= P_ACK; of_rollback <= 1'b1;   // repeat of an ACKed packet
                        end else if (!room) begin
                            tx_pid <= P_NAK; of_rollback <= 1'b1;
                        end else begin
                            tx_pid <= P_ACK; tg_out <= ~tg_out;
                            if (held) begin of_wr <= 1'b1; of_din <= hold; of_last <= 1'b1; end
                            of_commit <= 1'b1;
                        end
                    end
                end

                // ---- handshake after our data ----
                if (st == S_HSK && !is_token && pkt_pid != P_SOF) begin
                    if (pkt_ok && pkt_pid == P_ACK) begin
                        if (!ep1) ep0_in_ack <= 1'b1;
                        else begin
                            if_commit <= 1'b1; tg_in <= ~tg_in;
                            zlp_pend <= tx_saw_last && txcnt == BMPS;
                            if (tx_saw_last)
                                lasts <= lasts - 1'b1 + ((in_valid && in_ready && in_last) ? 1'b1 : 1'b0);
                        end
                    end else if (ep1) if_rollback <= 1'b1;
                end
            end
        end
    end
endmodule
