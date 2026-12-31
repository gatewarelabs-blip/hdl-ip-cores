// -----------------------------------------------------------------------------
// qspi_phy : one SPI / dual / quad transaction on the flash pins (mode 0).
//
//  Phases, in order, each optional:  command (1 lane) - address - mode byte -
//  dummy clocks - data.  Lane codes: 0 = 1 lane, 1 = 2 lanes, 2 = 4 lanes.
//  All settings are latched by `start`.
//    keep     leave cs_n low after the data; then `more` reads/writes `nbytes`
//             further bytes and `release_cs` ends the frame.
//    cs_off   give the clocks with cs_n held high.
//  sck = clk / (2*div), div >= 1.  Input pins are captured one full sck period
//  after the flash launches them, plus `rxdly` clk cycles.
//  `done` pulses when the transaction is over and all received bytes are out.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module qspi_phy #(
    parameter TARGET  = "FPGA",
    parameter CS_HIGH = 16               // minimum clk cycles with cs_n high between frames (>= 9)
) (
    input  wire        clk,
    input  wire        rst,

    input  wire [7:0]  div,
    input  wire [2:0]  rxdly,
    input  wire        start,
    input  wire        more,
    input  wire        release_cs,
    input  wire        keep,
    input  wire        cs_off,
    input  wire        has_cmd,
    input  wire [7:0]  cmd,
    input  wire [2:0]  naddr,            // 0 .. 4 address bytes
    input  wire [31:0] addr,
    input  wire [1:0]  alanes,
    input  wire        has_mode,
    input  wire [7:0]  mode,
    input  wire [5:0]  ndummy,
    input  wire [8:0]  nbytes,           // data bytes, 0 .. 256
    input  wire [1:0]  dlanes,
    input  wire        write,
    input  wire [7:0]  tx_byte,          // next byte to send
    output reg         tx_take,          // tx_byte was taken: present the following one
    output reg         rx_valid,
    output reg  [7:0]  rx_byte,
    output reg         done,
    output wire        idle,             // ready for `start`
    output wire        held,             // ready for `more` or `release_cs`

    output reg         sck,
    output reg         cs_n,
    output reg  [3:0]  io_o,
    output reg  [3:0]  io_oe,
    input  wire [3:0]  io_i
);
    localparam [2:0] S_IDLE = 3'd0, S_RUN = 3'd1, S_TAIL = 3'd2, S_GAP = 3'd3, S_DRAIN = 3'd4, S_HELD = 3'd5;
    localparam [2:0] P_CMD = 3'd0, P_ADDR = 3'd1, P_MODE = 3'd2, P_DUMMY = 3'd3, P_DATA = 3'd4, P_END = 3'd5;

    reg [2:0]  st, ph;
    reg [7:0]  dcnt, div_r, gap;
    reg [2:0]  rxdly_r;
    reg [5:0]  cnt;                      // sck cycles left in this phase (or byte)
    reg [8:0]  left;                     // data bytes left, including the current one
    reg [31:0] sh;
    reg        keep_r, hmode_r, wr_r, csoff_r;
    reg [2:0]  naddr_r;
    reg [31:0] addr_r;
    reg [7:0]  cmd_r, mode_r;
    reg [5:0]  nd_r;
    reg [1:0]  al_r, dl_r;

    assign idle = (st == S_IDLE);
    assign held = (st == S_HELD);

    wire tick = (dcnt == 8'd0);
    wire [7:0] reload = div_r - 8'd1;

    // ---- phase selection ---------------------------------------------------
    // next phase after `ph` (at a falling edge) / first phase (at start)
    function [2:0] after;
        input [2:0] cur;
        input       a, m, d, n;          // address, mode, dummy, data present
        begin
            if      (cur < P_ADDR  && a) after = P_ADDR;
            else if (cur < P_MODE  && m) after = P_MODE;
            else if (cur < P_DUMMY && d) after = P_DUMMY;
            else if (cur < P_DATA  && n) after = P_DATA;
            else                         after = P_END;
        end
    endfunction

    wire [2:0] first_ph = has_cmd ? P_CMD : after(P_CMD, naddr != 0, has_mode, ndummy != 0, nbytes != 0);
    wire [2:0] next_ph  = after(ph, naddr_r != 0, hmode_r, nd_r != 0, left != 0);

    function [5:0] bytecyc;
        input [1:0] l;
        bytecyc = (l == 2'd0) ? 6'd8 : (l == 2'd1) ? 6'd4 : 6'd2;
    endfunction

    function [3:0] pins;                 // values for the next sck cycle
        input [1:0] l;
        input [3:0] top;
        pins = (l == 2'd0) ? {3'b110, top[3]} : (l == 2'd1) ? {2'b11, top[3:2]} : top;
    endfunction

    function [3:0] drive;                // output enables: IO2/IO3 stay high (WP#, HOLD#) unless lanes need them
        input [1:0] l;
        drive = (l == 2'd0) ? 4'b1101 : (l == 2'd1) ? 4'b1111 : 4'b1111;
    endfunction

    // The values a phase starts with. `f` selects the un-latched inputs (at start).
    reg [2:0]  lp;                       // phase being loaded
    reg        lf, load;
    reg [31:0] l_sh;
    reg [5:0]  l_cnt;
    reg [3:0]  l_o, l_oe;
    reg [1:0]  xl, xd;
    reg        xw;
    always @* begin
        xl = lf ? alanes : al_r;
        xd = lf ? dlanes : dl_r;
        xw = lf ? write  : wr_r;
        l_sh = 32'hFFFFFFFF; l_cnt = 6'd1; l_o = 4'b1100; l_oe = 4'b1101;
        case (lp)
            P_CMD: begin
                l_sh = {lf ? cmd : cmd_r, 24'h0}; l_cnt = 6'd8;
                l_o = pins(2'd0, l_sh[31:28]);
            end
            P_ADDR: begin
                case (lf ? naddr : naddr_r)
                    3'd1:    l_sh = {(lf ? addr[7:0]  : addr_r[7:0]),  24'h0};
                    3'd2:    l_sh = {(lf ? addr[15:0] : addr_r[15:0]), 16'h0};
                    3'd3:    l_sh = {(lf ? addr[23:0] : addr_r[23:0]),  8'h0};
                    default: l_sh = lf ? addr : addr_r;
                endcase
                case (xl)
                    2'd0:    l_cnt = {(lf ? naddr : naddr_r), 3'b000};
                    2'd1:    l_cnt = {1'b0, (lf ? naddr : naddr_r), 2'b00};
                    default: l_cnt = {2'b00, (lf ? naddr : naddr_r), 1'b0};
                endcase
                l_o = pins(xl, l_sh[31:28]); l_oe = drive(xl);
            end
            P_MODE: begin
                l_sh = {lf ? mode : mode_r, 24'h0}; l_cnt = bytecyc(xl);
                l_o = pins(xl, l_sh[31:28]); l_oe = drive(xl);
            end
            P_DUMMY: begin
                l_cnt = lf ? ndummy : nd_r;
                l_oe = (xd == 2'd0) ? 4'b1101 : (xd == 2'd1) ? 4'b1100 : 4'b0000;
            end
            P_DATA: begin
                l_cnt = bytecyc(xd);
                if (xw) begin
                    l_sh = {tx_byte, 24'h0};
                    l_o = pins(xd, l_sh[31:28]); l_oe = drive(xd);
                end else
                    l_oe = (xd == 2'd0) ? 4'b1101 : (xd == 2'd1) ? 4'b1100 : 4'b0000;
            end
            default: ;
        endcase
    end

    // which phase is loaded this cycle
    wire fall      = (st == S_RUN) && tick && sck;
    wire byte_end  = fall && (cnt == 6'd1) && (ph == P_DATA);
    always @* begin
        load = 1'b0; lf = 1'b0; lp = P_END;
        if (st == S_IDLE && start)           begin load = 1'b1; lf = 1'b1; lp = first_ph; end
        else if (st == S_HELD && more)       begin load = 1'b1; lp = P_DATA; end
        else if (fall && cnt == 6'd1) begin
            if (ph == P_DATA && left > 9'd1) begin load = 1'b1; lp = P_DATA; end
            else if (ph != P_DATA && next_ph != P_END) begin load = 1'b1; lp = next_ph; end
        end
    end

    // ---- receive path ------------------------------------------------------
    reg [3:0] rx_q;                      // input register (place in the I/O block)
    reg [7:0] cap, cap_last;
    reg [7:0] rxsh;
    wire      cap_now = cap[rxdly_r];
    wire [7:0] rxsh_n = (dl_r == 2'd0) ? {rxsh[6:0], rx_q[1]} :
                        (dl_r == 2'd1) ? {rxsh[5:0], rx_q[1:0]} : {rxsh[3:0], rx_q};
    always @(posedge clk) begin
        rx_q     <= io_i;
        cap      <= rst ? 8'd0 : {cap[6:0], fall && ph == P_DATA && !wr_r};
        cap_last <= {cap_last[6:0], byte_end};
        if (cap_now) rxsh <= rxsh_n;
        rx_valid <= !rst && cap_now && cap_last[rxdly_r];
        if (cap_now && cap_last[rxdly_r]) rx_byte <= rxsh_n;
    end

    // ---- sequencing --------------------------------------------------------
    always @(posedge clk) begin
        done    <= 1'b0;
        tx_take <= 1'b0;
        if (dcnt != 8'd0) dcnt <= dcnt - 8'd1;
        if (gap  != 8'd0) gap  <= gap - 8'd1;

        if (rst) begin
            st <= S_IDLE; sck <= 1'b0; cs_n <= 1'b1; io_oe <= 4'b1101; io_o <= 4'b1100;
            dcnt <= 8'd0; gap <= 8'd0; ph <= P_END; left <= 9'd0;
        end else case (st)
            S_IDLE: if (start) begin
                div_r <= div; rxdly_r <= rxdly; keep_r <= keep; csoff_r <= cs_off;
                cmd_r <= cmd; naddr_r <= naddr; addr_r <= addr; al_r <= alanes;
                hmode_r <= has_mode; mode_r <= mode; nd_r <= ndummy; dl_r <= dlanes; wr_r <= write;
                left <= nbytes;
                cs_n <= cs_off;
                dcnt <= div - 8'd1;
                st <= S_RUN;
            end

            S_RUN: if (tick) begin
                dcnt <= reload;
                sck  <= ~sck;
                if (sck) begin                       // falling edge
                    if (cnt != 6'd1) begin
                        cnt <= cnt - 6'd1;
                        if (ph != P_DUMMY && !(ph == P_DATA && !wr_r)) begin
                            case ((ph == P_CMD) ? 2'd0 : (ph == P_DATA) ? dl_r : al_r)
                                2'd0:    begin sh <= {sh[30:0], 1'b1}; io_o <= pins(2'd0, sh[30:27]); end
                                2'd1:    begin sh <= {sh[29:0], 2'b11}; io_o <= pins(2'd1, sh[29:26]); end
                                default: begin sh <= {sh[27:0], 4'hF}; io_o <= pins(2'd2, sh[27:24]); end
                            endcase
                        end
                    end else begin
                        if (ph == P_DATA) left <= left - 9'd1;
                        if (!load) begin             // nothing left to clock
                            if (keep_r && !csoff_r) begin st <= S_DRAIN; gap <= 8'd10; end
                            else st <= S_TAIL;
                        end
                    end
                end
            end

            S_TAIL: if (tick) begin
                cs_n <= 1'b1; io_oe <= 4'b1101; io_o <= 4'b1100;
                gap <= CS_HIGH; st <= S_GAP;
            end

            S_GAP: if (gap == 8'd0) begin done <= 1'b1; st <= S_IDLE; end

            S_DRAIN: if (gap == 8'd0) begin done <= 1'b1; st <= S_HELD; end

            S_HELD: if (more) begin
                left <= nbytes; dcnt <= reload; st <= S_RUN;
            end else if (release_cs) begin
                dcnt <= reload; st <= S_TAIL;
            end

            default: st <= S_IDLE;
        endcase

        if (load && !rst) begin
            ph <= lp; sh <= l_sh; cnt <= l_cnt; io_o <= l_o; io_oe <= l_oe;
            if (lp == P_DATA && xw) tx_take <= 1'b1;
        end
    end
endmodule
