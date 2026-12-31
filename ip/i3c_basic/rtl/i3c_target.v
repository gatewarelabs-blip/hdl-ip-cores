// -----------------------------------------------------------------------------
// i3c_target : I3C Basic SDR target (basic edition).
//   Oversamples SCL/SDA with clk; SCL is never used as a clock and never driven.
//   Connect the pad as:  assign SDA = sda_oe ? sda_o : 1'bz;
//   Implements SDR private read/write, ENTDAA, SETDASA, SETAASA, the common
//   command codes, In-Band Interrupt with one Mandatory Data Byte, the HDR Exit
//   Pattern detector and the Target Reset Pattern. No HDR data modes.
//   Written from the public MIPI I3C Basic v1.2 specification; not certified.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module i3c_target #(
    parameter TARGET = "FPGA",                  // "FPGA" or "ASIC"
    parameter [47:0] PID = 48'h0000_0000_0001,  // 48-bit Provisioned ID, set your own
    parameter [7:0]  BCR = 8'h06,               // bit1 IBI capable, bit2 IBI payload
    parameter [7:0]  DCR = 8'h00,
    parameter [6:0]  STATIC_ADDR = 7'h00,       // 0 = no static address
    parameter [15:0] MWL_DEFAULT = 16'd256,
    parameter [15:0] MRL_DEFAULT = 16'd256,
    parameter AVAL_CYCLES  = 300,               // tAVAL (1 us) in clk cycles
    parameter STALL_CYCLES = 45000              // release SDA if SCL stops for 150 us
) (
    input  wire       clk,
    input  wire       rst,                      // synchronous, active high
    input  wire       scl_i,
    input  wire       sda_i,
    output reg        sda_o,
    output reg        sda_oe,

    output reg  [6:0] dyn_addr,
    output reg        dyn_valid,
    output reg  [1:0] activity,                 // last ENTASx state

    // private write (controller -> target)
    output reg        rx_valid,
    output reg  [7:0] rx_data,
    // private read (target -> controller); data must be present before the read
    input  wire       tx_valid,
    input  wire [7:0] tx_data,
    input  wire       tx_last,
    output reg        tx_ready,                 // byte taken

    // In-Band Interrupt: hold ibi_req until ibi_done
    input  wire       ibi_req,
    input  wire [7:0] ibi_mdb,
    output reg        ibi_done,
    output reg        ibi_nack,

    input  wire [3:0] pending_irq,              // GETSTATUS fields
    input  wire [7:0] vendor_status,

    output reg        protocol_err,
    output reg        periph_reset,             // Target Reset Pattern actions
    output reg        whole_reset
);
    localparam S_IDLE = 4'd0, S_ADDR = 4'd1, S_ACK = 4'd2, S_WR = 4'd3, S_RD = 4'd4,
               S_DAAID = 4'd5, S_DAAADDR = 4'd6, S_DAAACK = 4'd7, S_IBIACK = 4'd8, S_HDR = 4'd9;
    localparam W_CCC = 2'd0, W_BCAST = 2'd1, W_PRIV = 2'd2, W_DIR = 2'd3;
    localparam R_PRIV = 2'd0, R_GET = 2'd1, R_IBI = 2'd2;

    // ---- synchronisers and bus events ----
    wire scl, sda;
    cdc_sync #(.TARGET(TARGET), .W(2), .STAGES(2), .INIT(2'b11)) u_sync (.clk(clk), .d({scl_i, sda_i}), .q({scl, sda}));
    reg scl_q, sda_q;
    always @(posedge clk) begin
        scl_q <= rst ? 1'b1 : scl;
        sda_q <= rst ? 1'b1 : sda;
    end
    wire rise  = scl & ~scl_q;
    wire fall  = ~scl & scl_q;
    wire start = scl & scl_q & sda_q & ~sda;
    wire stop  = scl & scl_q & ~sda_q & sda;

    wire       frame_first_fall;  // first SCL fall after a START (not a repeated START)
    reg [3:0]  st, nxt;
    reg [6:0]  bcnt;            // rising edges seen in the current word
    reg [7:0]  sr, cur;
    reg        busy, arbitrable, arb, ack, last;
    reg [1:0]  wk, rk;
    reg        ccc_active, daa_mode, def_valid;
    reg        deaf;            // TE4: ignore the bus until STOP
    reg [7:0]  ccc, def, hi;
    reg [15:0] cidx;            // byte index within the message
    reg [15:0] mwl, mrl;
    reg        ibi_en, proto_sticky;
    reg [$clog2(AVAL_CYCLES+1)-1:0]  aval;
    reg [$clog2(STALL_CYCLES+1)-1:0] stall;

    wire ibi_want = ibi_req & ibi_en & dyn_valid & BCR[1];
    wire [7:0] ibi_hdr = {dyn_addr, 1'b1};
    wire [63:0] daa_word = {PID, BCR, DCR};
    assign frame_first_fall = fall & (st == S_ADDR) & (bcnt == 0) & arbitrable;

    // ---- HDR Exit Pattern (4 SDA falls) and Target Reset Pattern (14 edges) ----
    reg [4:0] edges;
    reg [2:0] falls;
    reg       rst_armed, rst_sr, escalate;
    reg [7:0] rst_action;
    reg       rst_cfg;           // RSTACT received since the last reset pattern
    wire hdr_exit = ~scl & sda_q & ~sda & (falls == 3'd3);
    wire rst_pattern = stop & rst_sr;
    reg  status_read;            // pulse: GETSTATUS was read

    always @(posedge clk) begin
        periph_reset <= 1'b0;
        whole_reset  <= 1'b0;
        if (rst) begin
            edges <= 0; falls <= 0; rst_armed <= 0; rst_sr <= 0; escalate <= 0;
        end else begin
            if (scl) begin
                edges <= 0; falls <= 0;
            end else if (sda != sda_q) begin
                if (edges != 5'd31) edges <= edges + 1'b1;
                if (sda_q && falls != 3'd4) falls <= falls + 1'b1;
            end
            if (rise && edges >= 5'd14) rst_armed <= 1'b1;
            if (fall) begin rst_armed <= 0; rst_sr <= 0; end
            if (start && rst_armed) rst_sr <= 1'b1;
            if (stop && rst_sr) begin
                rst_armed <= 0; rst_sr <= 0;
                if (rst_cfg) begin
                    periph_reset <= (rst_action == 8'h01);
                    whole_reset  <= (rst_action == 8'h02);
                end else begin                   // default: peripheral, then escalate
                    periph_reset <= ~escalate;
                    whole_reset  <= escalate;
                    escalate     <= 1'b1;
                end
            end
            if (rst_cfg || status_read) escalate <= 1'b0;
        end
    end

    // ---- direct CCC support ----
    wire def_zero = ~def_valid | (def == 8'h00);
    reg can_get, can_set;
    reg [2:0] glen;
    reg [7:0] gbyte;
    always @(*) begin
        can_get = 1'b1; glen = 3'd1;
        case (ccc)
            8'h8B: glen = 3'd2;                          // GETMWL
            8'h8C: glen = BCR[2] ? 3'd3 : 3'd2;          // GETMRL
            8'h8D: glen = 3'd6;                          // GETPID
            8'h8E, 8'h8F: glen = 3'd1;                   // GETBCR, GETDCR
            8'h90: begin glen = 3'd2; can_get = def_zero; end     // GETSTATUS
            8'h95: begin glen = 3'd2; can_get = ~def_valid; end   // GETCAPS
            8'h9A: can_get = def_valid & (def == 8'h81 || def == 8'h82); // RSTACT read
            default: can_get = 1'b0;
        endcase
        case (ccc)
            8'h80, 8'h81, 8'h82, 8'h83, 8'h84, 8'h85, 8'h88, 8'h89, 8'h8A: can_set = 1'b1;
            8'h9A: can_set = def_valid & (def <= 8'h02);
            default: can_set = 1'b0;
        endcase
    end

    always @(*) begin
        gbyte = 8'h00;
        case (ccc)
            8'h8B: gbyte = cidx[0] ? mwl[7:0] : mwl[15:8];
            8'h8C: gbyte = (cidx == 0) ? mrl[15:8] : (cidx == 1) ? mrl[7:0] : 8'h01;
            8'h8D: gbyte = PID >> (8 * (5 - cidx[2:0]));
            8'h8E: gbyte = BCR;
            8'h8F: gbyte = DCR;
            8'h90: gbyte = cidx[0] ? {2'b00, proto_sticky, 1'b0, pending_irq} : vendor_status;
            8'h95: gbyte = cidx[0] ? 8'h02 : 8'h00;      // v1.2, no HDR, no groups
            8'h9A: gbyte = (def == 8'h81) ? 8'h00 : 8'h81; // return time: 1 ms, 1 s
            default: gbyte = 8'h00;
        endcase
    end

    wire [6:0] a_in  = sr[6:0];
    wire       rnw   = sda;
    wire       is_7e = (a_in == 7'h7E);
    wire       restricted = (a_in == 7'h7F) | (a_in == 7'h7C) | (a_in == 7'h7A) | (a_in == 7'h76) |
                            (a_in == 7'h6E) | (a_in == 7'h5E) | (a_in == 7'h3E);

    wire       rd_last = (rk == R_IBI) ? 1'b1 :
                         (rk == R_GET) ? (cidx == {13'd0, glen} - 1'b1) :
                         (~tx_valid | tx_last | (cidx + 1'b1 >= mrl));
    wire [7:0] rd_byte = (rk == R_IBI) ? ibi_mdb : (rk == R_GET) ? gbyte : (tx_valid ? tx_data : 8'h00);

    task release_sda; begin sda_oe <= 1'b0; sda_o <= 1'b1; end endtask

    always @(posedge clk) begin
        rx_valid <= 0; tx_ready <= 0; ibi_done <= 0; ibi_nack <= 0; protocol_err <= 0;
        if (rst) begin
            st <= S_IDLE; busy <= 0; sda_oe <= 0; sda_o <= 1; dyn_valid <= 0; dyn_addr <= 0;
            ccc_active <= 0; daa_mode <= 0; def_valid <= 0; ibi_en <= 1; proto_sticky <= 0;
            mwl <= MWL_DEFAULT; mrl <= MRL_DEFAULT; activity <= 0; aval <= 0; stall <= 0;
            rst_cfg <= 0; rst_action <= 8'h01; arb <= 0; status_read <= 0; bcnt <= 0; cidx <= 0;
            ccc <= 0; def <= 0; arbitrable <= 0; deaf <= 0;
        end else begin
            // bus available timer for a target-initiated START
            if (busy || !scl || !sda) aval <= 0;
            else if (aval != AVAL_CYCLES) aval <= aval + 1'b1;
            if (!busy && st == S_IDLE && ibi_want && aval == AVAL_CYCLES) begin
                sda_oe <= 1'b1; sda_o <= 1'b0;
            end

            status_read <= 1'b0;
            if (rst_pattern || frame_first_fall) begin rst_cfg <= 0; rst_action <= 8'h01; end

            if (st == S_HDR) begin
                release_sda;
                if (hdr_exit) begin st <= S_IDLE; ccc_active <= 0; daa_mode <= 0; end
                if (stop) busy <= 0;
            end else if (start) begin
                st <= deaf ? S_IDLE : S_ADDR; bcnt <= 0; busy <= 1; arbitrable <= ~busy;
                arb <= ~busy & ibi_want;
                if (!(~busy & ibi_want)) release_sda;
            end else if (stop) begin
                st <= S_IDLE; busy <= 0; ccc_active <= 0; daa_mode <= 0; def_valid <= 0; deaf <= 0;
                release_sda;
            end else if (rise) begin
                sr <= {sr[6:0], sda};
                case (st)
                S_ADDR: begin
                    bcnt <= bcnt + 1'b1;
                    if (arb && !sda_oe && !sda) arb <= 0;           // lost arbitration
                    if (bcnt == 7'd7) begin
                        bcnt <= 0; cidx <= 0; arb <= 0;
                        st <= S_ACK; ack <= 0; nxt <= S_IDLE;
                        if (arb && !(!sda_oe && !sda)) begin
                            st <= S_IBIACK;
                        end else if (daa_mode) begin
                            if (is_7e && rnw && !dyn_valid) begin ack <= 1; nxt <= S_DAAID; end
                            else if (!(is_7e && rnw) && !dyn_valid) begin     // TE4
                                daa_mode <= 0; deaf <= 1; proto_sticky <= 1; protocol_err <= 1;
                            end
                        end else if (dyn_valid && ((is_7e && rnw) || (restricted && !rnw))) begin
                            st <= S_HDR; proto_sticky <= 1; protocol_err <= 1;   // TE0
                        end else if (is_7e && !rnw) begin
                            ack <= 1; nxt <= S_WR; wk <= W_CCC; ccc_active <= 0; def_valid <= 0;
                        end else if (dyn_valid && a_in == dyn_addr) begin
                            if (ccc_active && ccc[7]) begin
                                if (rnw && can_get) begin ack <= 1; nxt <= S_RD; rk <= R_GET; end
                                else if (!rnw && can_set) begin
                                    ack <= 1; nxt <= S_WR; wk <= W_DIR;
                                    if (ccc >= 8'h82 && ccc <= 8'h85) activity <= ccc[1:0] - 2'd2;
                                    if (ccc == 8'h9A) begin rst_cfg <= 1; rst_action <= def; end
                                end
                            end else if (rnw) begin
                                if (tx_valid) begin ack <= 1; nxt <= S_RD; rk <= R_PRIV; end
                            end else begin
                                ack <= 1; nxt <= S_WR; wk <= W_PRIV;
                            end
                        end else if (ccc_active && ccc == 8'h87 && !dyn_valid && STATIC_ADDR != 0 &&
                                     a_in == STATIC_ADDR && !rnw) begin
                            ack <= 1; nxt <= S_WR; wk <= W_DIR;
                        end
                    end
                end
                S_ACK: begin
                    bcnt <= 0;
                    if (!ack) st <= S_IDLE;
                    else begin
                        st <= nxt;
                        if (nxt == S_WR) release_sda;               // hand-off to push-pull
                    end
                end
                S_IBIACK: begin
                    bcnt <= 0;
                    if (!sda) begin
                        if (BCR[2]) begin st <= S_RD; rk <= R_IBI; sda_oe <= 1; sda_o <= 0; end
                        else begin st <= S_IDLE; ibi_done <= 1; end
                    end else begin st <= S_IDLE; ibi_nack <= 1; end
                end
                S_WR: begin
                    bcnt <= bcnt + 1'b1;
                    if (bcnt == 7'd8) begin
                        bcnt <= 0;
                        if (sda != ~^sr) begin                       // parity error
                            st <= (wk == W_CCC) ? S_HDR : S_IDLE;    // TE1 / TE2
                            proto_sticky <= 1; protocol_err <= 1;
                        end else begin
                            cidx <= cidx + 1'b1;
                            case (wk)
                            W_CCC: begin
                                ccc <= sr; ccc_active <= 1; def_valid <= 0; cidx <= 0;
                                wk <= W_BCAST;
                                if (sr == 8'h06) dyn_valid <= 0;                    // RSTDAA
                                // every target tracks DAA mode: 7E/R is legal until STOP
                                if (sr == 8'h07) begin daa_mode <= 1; st <= S_IDLE; end
                                if (sr[7:3] == 5'b00100) st <= S_HDR;               // ENTHDRx
                                if (sr >= 8'h02 && sr <= 8'h05) activity <= sr[1:0] - 2'd2;
                                if (sr == 8'h29 && STATIC_ADDR != 0 && !dyn_valid) begin
                                    dyn_addr <= STATIC_ADDR; dyn_valid <= 1;        // SETAASA
                                end
                            end
                            W_BCAST: if (ccc[7]) begin def <= sr; def_valid <= 1; end
                                else case (ccc)
                                    8'h00: if (sr[0]) ibi_en <= 1;
                                    8'h01: if (sr[0]) ibi_en <= 0;
                                    8'h09: if (cidx == 0) hi <= sr; else if (cidx == 1 && {hi, sr} != 0) mwl <= {hi, sr};
                                    8'h0A: if (cidx == 0) hi <= sr; else if (cidx == 1 && {hi, sr} != 0) mrl <= {hi, sr};
                                    8'h2A: if (cidx == 0 && sr <= 8'h02) begin rst_cfg <= 1; rst_action <= sr; end
                                    default: ;
                                endcase
                            W_PRIV: if (cidx < mwl) begin rx_valid <= 1; rx_data <= sr; end
                            W_DIR: case (ccc)
                                8'h80: if (sr[0]) ibi_en <= 1;
                                8'h81: if (sr[0]) ibi_en <= 0;
                                8'h87: if (cidx == 0) begin dyn_addr <= sr[7:1]; dyn_valid <= 1; end
                                8'h88: if (cidx == 0) dyn_addr <= sr[7:1];
                                8'h89: if (cidx == 0) hi <= sr; else if (cidx == 1 && {hi, sr} != 0) mwl <= {hi, sr};
                                8'h8A: if (cidx == 0) hi <= sr; else if (cidx == 1 && {hi, sr} != 0) mrl <= {hi, sr};
                                default: ;
                            endcase
                            endcase
                        end
                    end
                end
                S_RD: begin
                    bcnt <= bcnt + 1'b1;
                    if (bcnt == 7'd8) begin                          // T-bit: hand SDA back
                        release_sda; bcnt <= 0; cidx <= cidx + 1'b1;
                        if (last) begin
                            st <= S_IDLE;
                            if (rk == R_IBI) ibi_done <= 1;
                            if (rk == R_GET && ccc == 8'h90) begin proto_sticky <= 0; status_read <= 1; end
                        end
                    end
                end
                S_DAAID: begin
                    bcnt <= bcnt + 1'b1;
                    if (!sda_oe && !sda) st <= S_IDLE;               // lost, wait for next Sr
                    else if (bcnt == 7'd63) begin st <= S_DAAADDR; bcnt <= 0; end
                end
                S_DAAADDR: begin
                    bcnt <= bcnt + 1'b1;
                    if (bcnt == 7'd7) begin
                        st <= S_DAAACK; bcnt <= 0;
                        ack <= (sda == ~^sr[6:0]);
                        if (sda != ~^sr[6:0]) begin proto_sticky <= 1; protocol_err <= 1; end   // TE3
                    end
                end
                S_DAAACK: begin
                    st <= S_IDLE;
                    if (ack) begin dyn_addr <= sr[7:1]; dyn_valid <= 1; end
                end
                default: ;
                endcase
            end else if (fall) begin
                case (st)
                S_IDLE: release_sda;
                S_ADDR: if (arb) begin sda_o <= 1'b0; sda_oe <= ~ibi_hdr[3'd7 - bcnt[2:0]]; end
                        else release_sda;
                S_ACK, S_DAAACK: begin sda_o <= 1'b0; sda_oe <= ack; end
                S_WR, S_DAAADDR, S_IBIACK: release_sda;
                S_RD: begin
                    if (bcnt == 0) begin
                        cur <= rd_byte; last <= rd_last;
                        sda_oe <= 1; sda_o <= rd_byte[7];
                        if (rk == R_PRIV) tx_ready <= tx_valid;
                    end else if (bcnt < 7'd8) begin
                        sda_oe <= 1; sda_o <= cur[3'd7 - bcnt[2:0]];
                    end else begin
                        sda_oe <= 1; sda_o <= ~last;
                    end
                end
                S_DAAID: begin
                    sda_o <= 1'b0;
                    sda_oe <= ~daa_word[6'd63 - bcnt[5:0]];
                end
                default: ;
                endcase
            end

            // Whole Target reset returns the I3C logic to its default state
            if (whole_reset) begin
                st <= S_IDLE; release_sda; dyn_valid <= 0; ccc_active <= 0; daa_mode <= 0; deaf <= 0;
                ibi_en <= 1; mwl <= MWL_DEFAULT; mrl <= MRL_DEFAULT; activity <= 0;
            end

            // SCL stopped in the middle of a read: give up the bus
            if (scl != scl_q || st != S_RD) stall <= 0;
            else if (stall != STALL_CYCLES) stall <= stall + 1'b1;
            if (st == S_RD && stall == STALL_CYCLES) begin st <= S_IDLE; release_sda; end
        end
    end
endmodule
