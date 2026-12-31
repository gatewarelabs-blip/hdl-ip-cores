// -----------------------------------------------------------------------------
// i3c_controller : I3C Basic SDR primary controller (basic edition).
//   One command = one private transfer, CCC, ENTDAA run, HDR Exit Pattern or
//   Target Reset Pattern. Every transfer begins START (or repeated START),
//   7'h7E/W. In-Band Interrupts are serviced automatically.
//   Connect the pads as:  assign SCL = scl_o;
//                         assign SDA = sda_oe ? sda_o : 1'bz;
//   od_pullup_en may switch the open-drain class pull-up resistor.
//   Written from the public MIPI I3C Basic v1.2 specification; not certified.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module i3c_controller #(
    parameter TARGET = "FPGA",            // "FPGA" or "ASIC"
    parameter CLK_HZ = 100_000_000,       // frequency of clk
    parameter SCL_HZ = 12_500_000,        // push-pull SCL, never exceeded
    parameter [7:0] IBI_MAX = 8'd1        // most bytes read after an IBI
) (
    input  wire       clk,
    input  wire       rst,                // synchronous, active high

    output reg        scl_o,
    input  wire       sda_i,
    output reg        sda_o,
    output reg        sda_oe,
    output wire       od_pullup_en,

    // command
    input  wire       cmd_valid,
    output wire       cmd_ready,
    input  wire [2:0] cmd_type,           // see CMD_* below
    input  wire       cmd_rnw,
    input  wire [6:0] cmd_addr,
    input  wire [7:0] cmd_ccc,
    input  wire       cmd_def_en,         // send cmd_def after the CCC code
    input  wire [7:0] cmd_def,
    input  wire [7:0] cmd_len,            // data bytes (read: most to accept, >= 1)
    input  wire       cmd_stop,           // 1: end with STOP, 0: keep the frame

    input  wire       wvalid,
    input  wire [7:0] wdata,
    output reg        wready,             // byte taken
    output reg        rvalid,
    output reg  [7:0] rdata,

    output reg        done,               // pulse, with the results below
    output reg        nack,               // address was not acknowledged
    output reg  [7:0] rcount,             // bytes read

    // Dynamic Address Assignment (ENTDAA)
    output reg        daa_id_valid,       // held until daa_addr_valid
    output reg [63:0] daa_id,             // {PID, BCR, DCR}
    input  wire       daa_addr_valid,
    input  wire [6:0] daa_addr,
    output reg        daa_reject,         // pulse: target refused the address

    // In-Band Interrupt
    output reg  [6:0] ibi_addr,
    input  wire       ibi_accept,         // may depend on ibi_addr
    input  wire       ibi_has_data,       // target's BCR[2], may depend on ibi_addr
    output reg        ibi_valid,          // pulse: IBI accepted and complete
    output reg        ibi_data_valid,
    output reg  [7:0] ibi_data
);
    localparam CMD_PRIVATE = 3'd0, CMD_CCC = 3'd1, CMD_ENTDAA = 3'd2,
               CMD_HDR_EXIT = 3'd3, CMD_TARGET_RESET = 3'd4;

    // ---- timing in clk cycles ----
    function integer ns2cyc;
        input integer ns;
        ns2cyc = ((CLK_HZ / 1000) * ns + 999999) / 1000000;
    endfunction
    function integer atleast;
        input integer a, b;
        atleast = (a > b) ? a : b;
    endfunction
    localparam PERIOD  = atleast((CLK_HZ + SCL_HZ - 1) / SCL_HZ, 8);
    localparam PP_HIGH = PERIOD / 2;
    localparam PP_LOW  = PERIOD - PP_HIGH;
    localparam OD_LOW  = atleast(ns2cyc(220), PP_LOW);
    localparam INIT_HI = atleast(ns2cyc(200), PP_HIGH);   // first address after reset
    localparam TCAS    = atleast(ns2cyc(40), 4);
    localparam TBUF    = atleast(ns2cyc(500), 6);
    localparam TW      = $clog2(OD_LOW + INIT_HI + TBUF + 2*TCAS + 2*PERIOD + 1);

    // ---- bit engine ----
    localparam O_WAIT = 3'd0, O_BIT = 3'd1, O_START = 3'd2, O_SR = 3'd3,
               O_STOP = 3'd4, O_TOG = 3'd5, O_PSTOP = 3'd6, O_IDLE = 3'd7;
    localparam K_PLAIN = 2'd0, K_ACKW = 2'd1, K_TREAD = 2'd2;

    reg [2:0]    op;
    reg [1:0]    kind;
    reg          od, drv, val;            // bit attributes
    reg          t_abort;                 // end a read at this T-bit
    reg          init_high;
    reg [TW-1:0] t;
    reg          cap;                     // SDA captured as SCL rises
    reg [4:0]    tog;
    reg [4:0]    tog_n;

    wire [TW-1:0] low_len  = od ? OD_LOW : PP_LOW;
    wire [TW-1:0] high_len = (od && init_high) ? INIT_HI : PP_HIGH;
    wire          abort_now = (kind == K_TREAD) && cap && t_abort;
    wire [TW-1:0] bit_end  = low_len + high_len + (abort_now ? TCAS : 0) - 1'b1;

    reg op_end;
    always @(*) begin
        case (op)
            O_BIT:   op_end = (t == bit_end);
            O_START: op_end = (t == TCAS - 1);
            O_SR:    op_end = (t == PP_LOW + PP_HIGH + TCAS - 1);
            O_STOP:  op_end = (t == PP_LOW + 2*PP_HIGH + TBUF - 1);
            O_PSTOP: op_end = (t == TBUF - 1);
            O_TOG:   op_end = (t == PP_HIGH - 1) && (tog == tog_n);
            default: op_end = 1'b1;
        endcase
    end

    wire sda_s;
    cdc_sync #(.TARGET(TARGET), .W(1), .STAGES(2), .INIT(1'b1)) u_sync (.clk(clk), .d(sda_i), .q(sda_s));

    // ---- sequencer ----
    localparam F_IDLE = 5'd0,  F_HDR = 5'd1,   F_HACK = 5'd2,  F_CCC = 5'd3,   F_DEF = 5'd4,
               F_WDATA = 5'd5, F_SR = 5'd6,    F_ADDR = 5'd7,  F_AACK = 5'd8,  F_RDATA = 5'd9,
               F_DSR = 5'd10,  F_DADDR = 5'd11, F_DACK = 5'd12, F_DID = 5'd13, F_DWAIT = 5'd14,
               F_DA = 5'd15,   F_DAACK = 5'd16, F_END = 5'd17,  F_DONE = 5'd18, F_EXIT = 5'd19,
               F_IBIRD = 5'd20, F_IBIACK = 5'd21, F_IBIDATA = 5'd22, F_IBIEND = 5'd23,
               F_WFETCH = 5'd24, F_RSTSR = 5'd25, F_RSTP = 5'd26, F_GO = 5'd27;
    reg [4:0] f;
    reg [6:0] n;                 // bit number
    reg [8:0] sh;                // bits being sent
    reg [8:0] rsh;               // bits received
    reg [7:0] left;              // write bytes still to send
    reg       held;              // frame kept open (no STOP)
    reg       pending;           // command accepted, still to run
    reg       arbitrating, lost;
    reg       first_frame;

    reg [2:0] c_type;
    reg       c_rnw, c_def_en, c_stop;
    reg [6:0] c_addr;
    reg [7:0] c_ccc, c_def, c_len;

    wire c_direct = c_ccc[7];
    wire c_read   = c_rnw & (c_type == CMD_PRIVATE || (c_type == CMD_CCC && c_direct));

    assign cmd_ready    = (f == F_IDLE) && !pending && (op == O_IDLE);
    assign od_pullup_en = sda_oe ? (od && !sda_o) : od;

    // issue helpers
    task issue;
        input [2:0] o;
        begin op <= o; t <= 0; end
    endtask
    task put_bit;               // one bit: open drain?, drive?, value, kind
        input i_od, i_drv, i_val;
        input [1:0] i_kind;
        begin od <= i_od; drv <= i_drv; val <= i_val; kind <= i_kind; issue(O_BIT); end
    endtask

    wire       parity = ~^wdata;
    wire [7:0] rbyte  = {rsh[6:0], cap};

    always @(posedge clk) begin
        done <= 0; wready <= 0; rvalid <= 0; daa_reject <= 0; ibi_valid <= 0; ibi_data_valid <= 0;
        if (rst) begin
            op <= O_IDLE; f <= F_IDLE; t <= 0; scl_o <= 1; sda_oe <= 0; sda_o <= 1;
            held <= 0; pending <= 0; daa_id_valid <= 0; nack <= 0; rcount <= 0; first_frame <= 1;
            od <= 1; drv <= 0; val <= 1; kind <= K_PLAIN; t_abort <= 0; init_high <= 0; cap <= 1;
            tog <= 0; tog_n <= 0; arbitrating <= 0; lost <= 0; n <= 0;
        end else begin
            if (cmd_valid && cmd_ready) begin
                pending <= 1; nack <= 0; rcount <= 0;
                c_type <= cmd_type; c_rnw <= cmd_rnw; c_addr <= cmd_addr; c_ccc <= cmd_ccc;
                c_def_en <= cmd_def_en; c_def <= cmd_def; c_len <= cmd_len; c_stop <= cmd_stop;
            end

            // ---- pin actions ----
            if (op != O_IDLE && op != O_WAIT) t <= t + 1'b1;
            case (op)
            O_WAIT: scl_o <= 1'b0;
            O_BIT: begin
                if (t == 0) scl_o <= 1'b0;
                if (t == 1) begin sda_oe <= od ? (drv & ~val) : drv; sda_o <= od ? 1'b0 : val; end
                if (t == low_len) begin
                    scl_o <= 1'b1;
                    cap <= sda_i;          // stable by protocol: set up during SCL low
                    if ((kind == K_ACKW || kind == K_TREAD) && !sda_i) begin sda_oe <= 1; sda_o <= 0; end
                end
                if (abort_now && t == low_len + high_len - 1) begin sda_oe <= 1; sda_o <= 0; end
            end
            O_START: if (t == 0) begin sda_oe <= 1; sda_o <= 0; end
            O_SR: begin
                if (t == 0) scl_o <= 1'b0;
                if (t == 1) begin sda_oe <= 0; sda_o <= 1; end
                if (t == PP_LOW - 1) begin sda_oe <= 1; sda_o <= 1; end
                if (t == PP_LOW) scl_o <= 1'b1;
                if (t == PP_LOW + PP_HIGH) sda_o <= 1'b0;
            end
            O_STOP: begin
                if (t == 0) scl_o <= 1'b0;
                if (t == 1) begin sda_oe <= 1; sda_o <= 0; end
                if (t == PP_LOW) scl_o <= 1'b1;
                if (t == PP_LOW + PP_HIGH) sda_o <= 1'b1;
                if (t == PP_LOW + 2*PP_HIGH) sda_oe <= 1'b0;
            end
            O_PSTOP: begin
                if (t == 0) begin sda_oe <= 1; sda_o <= 1; end
                if (t == PP_HIGH) sda_oe <= 0;
            end
            O_TOG: begin
                if (t == 0) scl_o <= 1'b0;
                if (t == PP_HIGH - 1 && tog != tog_n) begin
                    t <= 0; tog <= tog + 1'b1;
                    sda_oe <= 1; sda_o <= ~tog[0];          // 1,0,1,0 ...
                end
            end
            default: ;
            endcase

            // ---- sequencing, when the current operation is complete ----
            if (op_end) begin
                case (f)
                F_IDLE: begin
                    op <= O_IDLE; init_high <= 0; t_abort <= 0;
                    if (!held && !sda_s && op == O_IDLE) begin
                        // a target pulled SDA low: In-Band Interrupt request
                        issue(O_START); f <= F_IBIRD; n <= 0; arbitrating <= 0;
                    end else if (pending && op == O_IDLE) begin
                        f <= F_GO; n <= 0;
                    end
                end
                F_GO: if (c_type == CMD_TARGET_RESET && !held && n != 7'd1) begin
                    issue(O_START); n <= 7'd1;     // the pattern must be inside a frame
                end else begin
                    arbitrating <= ~held; lost <= 0; n <= 0; sh <= {8'hFC, 1'b1};
                    if (c_type == CMD_HDR_EXIT) begin
                        tog <= 0; tog_n <= 5'd8; issue(O_TOG); f <= F_EXIT;
                    end else if (c_type == CMD_TARGET_RESET) begin
                        tog <= 0; tog_n <= 5'd15; issue(O_TOG); f <= F_RSTSR;
                    end else begin
                        init_high <= first_frame;
                        issue(held ? O_SR : O_START); f <= F_HDR;
                    end
                end
                F_HDR: begin                      // 7'h7E, W
                    if (n != 0 && arbitrating && sh[8] && !cap) lost <= 1;   // previous bit lost
                    if (n != 0) rsh <= {rsh[7:0], cap};
                    if (n == 0) begin
                        put_bit(arbitrating, 1'b1, sh[8], K_PLAIN);
                        n <= 1;
                    end else if (n < 8) begin
                        if (lost || (arbitrating && sh[8] && !cap)) put_bit(1'b1, 1'b0, 1'b1, K_PLAIN);
                        else put_bit(arbitrating, 1'b1, sh[7], K_PLAIN);
                        sh <= {sh[7:0], 1'b1}; n <= n + 1'b1;
                    end else if (lost || (arbitrating && sh[8] && !cap)) begin
                        // an interrupting target won the address: serve it first
                        ibi_addr <= rsh[6:0]; lost <= 0;
                        f <= F_IBIACK; n <= {6'd0, cap};
                        op <= O_WAIT;
                    end else begin
                        put_bit(1'b1, 1'b0, 1'b1, K_ACKW); f <= F_HACK;
                    end
                end
                F_HACK: begin
                    if (cap) begin                 // nobody answered 7E: recover (CE2)
                        nack <= 1; tog <= 0; tog_n <= 5'd8; issue(O_TOG); f <= F_EXIT;
                    end else begin
                        n <= 0;
                        case (c_type)
                        CMD_PRIVATE: begin issue(O_SR); f <= F_ADDR; sh <= {c_addr, c_rnw, 1'b1}; end
                        CMD_CCC:     begin sh <= {c_ccc, ~^c_ccc}; f <= F_CCC; op <= O_WAIT; end
                        default:     begin sh <= {8'h07, ~^8'h07}; f <= F_CCC; op <= O_WAIT; end
                        endcase
                    end
                end
                F_CCC, F_DEF, F_WDATA: begin       // send 9 bits of sh
                    if (n < 9) begin
                        put_bit(1'b0, 1'b1, sh[8], K_PLAIN); sh <= {sh[7:0], 1'b1}; n <= n + 1'b1;
                    end else begin
                        n <= 0; op <= O_WAIT;
                        if (f == F_CCC && c_type == CMD_ENTDAA) begin
                            f <= F_DSR;
                        end else if (f == F_CCC && c_def_en) begin
                            sh <= {c_def, ~^c_def}; f <= F_DEF;
                        end else if (f != F_WDATA && c_type == CMD_CCC && c_direct) begin
                            f <= F_SR;
                        end else if (f == F_WDATA) begin
                            left <= left - 1'b1;
                            f <= (left == 8'd1) ? F_END : F_WFETCH;
                        end else begin
                            left <= c_len;
                            f <= (c_len == 0) ? F_END : F_WFETCH;
                        end
                    end
                end
                F_WFETCH: if (wvalid) begin        // SCL is held low while waiting
                    sh <= {wdata, parity}; wready <= 1; f <= F_WDATA; n <= 0;
                end
                F_SR: begin issue(O_SR); f <= F_ADDR; sh <= {c_addr, c_rnw, 1'b1}; n <= 0; end
                F_ADDR: begin
                    if (n < 8) begin
                        put_bit(1'b0, 1'b1, sh[8], K_PLAIN); sh <= {sh[7:0], 1'b1}; n <= n + 1'b1;
                    end else begin
                        put_bit(1'b1, 1'b0, 1'b1, c_read ? K_PLAIN : K_ACKW); f <= F_AACK;
                    end
                end
                F_AACK: begin
                    n <= 0; op <= O_WAIT;
                    if (cap) begin nack <= 1; f <= F_END; end
                    else if (c_read) f <= F_RDATA;
                    else begin left <= c_len; f <= (c_len == 0) ? F_END : F_WFETCH; end
                end
                F_RDATA: begin
                    if (n != 0) rsh <= {rsh[7:0], cap};
                    if (n < 8) begin
                        put_bit(1'b0, 1'b0, 1'b1, K_PLAIN); n <= n + 1'b1;
                    end else if (n == 8) begin
                        t_abort <= ({1'b0, rcount} + 9'd1 >= {1'b0, c_len});
                        put_bit(1'b0, 1'b0, 1'b1, K_TREAD); n <= n + 1'b1;
                    end else begin
                        rvalid <= 1; rdata <= rsh[7:0]; rcount <= rcount + 1'b1;
                        t_abort <= 0; n <= 0; op <= O_WAIT;
                        f <= (!cap || t_abort) ? F_END : F_RDATA;
                    end
                end
                // ---- ENTDAA rounds ----
                F_DSR: begin issue(O_SR); f <= F_DADDR; sh <= {8'hFD, 1'b1}; n <= 0; end
                F_DADDR: begin
                    if (n < 8) begin
                        put_bit(1'b0, 1'b1, sh[8], K_PLAIN); sh <= {sh[7:0], 1'b1}; n <= n + 1'b1;
                    end else begin put_bit(1'b1, 1'b0, 1'b1, K_PLAIN); f <= F_DACK; end
                end
                F_DACK: begin
                    n <= 0; op <= O_WAIT;
                    f <= cap ? F_END : F_DID;      // NACK: everyone has an address
                end
                F_DID: begin
                    if (n != 0) daa_id <= {daa_id[62:0], cap};
                    if (n < 7'd64) begin put_bit(1'b1, 1'b0, 1'b1, K_PLAIN); n <= n + 1'b1; end
                    else begin f <= F_DWAIT; op <= O_WAIT; daa_id_valid <= 1; end
                end
                F_DWAIT: if (daa_addr_valid) begin
                    daa_id_valid <= 0; sh <= {daa_addr, ~^daa_addr, 1'b1}; n <= 0; f <= F_DA;
                end
                F_DA: begin
                    if (n < 8) begin
                        put_bit(1'b1, 1'b1, sh[8], K_PLAIN); sh <= {sh[7:0], 1'b1}; n <= n + 1'b1;
                    end else begin put_bit(1'b1, 1'b0, 1'b1, K_PLAIN); f <= F_DAACK; end
                end
                F_DAACK: begin
                    if (cap) daa_reject <= 1;
                    n <= 0; op <= O_WAIT; f <= F_DSR;
                end
                // ---- end of a command ----
                F_END: begin
                    if (c_stop || c_type == CMD_ENTDAA) begin issue(O_STOP); held <= 0; first_frame <= 0; end
                    else begin op <= O_IDLE; held <= 1; end
                    f <= F_DONE;
                end
                F_DONE: begin done <= 1; pending <= 0; op <= O_IDLE; f <= F_IDLE; end
                F_EXIT: begin issue(O_STOP); held <= 0; f <= F_DONE; end
                F_RSTSR: begin issue(O_SR); f <= F_RSTP; end
                F_RSTP: begin issue(O_PSTOP); held <= 0; f <= F_DONE; end
                // ---- In-Band Interrupt ----
                F_IBIRD: begin                     // target drives address and R
                    if (n != 0) rsh <= {rsh[7:0], cap};
                    if (n < 8) begin put_bit(1'b1, 1'b0, 1'b1, K_PLAIN); n <= n + 1'b1; end
                    else begin ibi_addr <= rsh[6:0]; n <= {6'd0, cap}; f <= F_IBIACK; op <= O_WAIT; end
                end
                F_IBIACK: begin                    // n[0] = RnW; only interrupts are accepted
                    if (n[1]) begin
                        lost <= 0; n <= 0; op <= O_WAIT;
                        if (!val && ibi_has_data) begin
                            f <= F_IBIDATA; left <= 0;
                            sda_oe <= 0;           // target now holds SDA low: hand over
                        end
                        else begin ibi_valid <= ~val; f <= F_IBIEND; end
                    end else begin
                        put_bit(1'b1, 1'b1, ~(ibi_accept & n[0]), K_PLAIN);
                        n <= {5'd0, 1'b1, n[0]};
                    end
                end
                F_IBIDATA: begin
                    if (n != 0) rsh <= {rsh[7:0], cap};
                    if (n < 8) begin
                        put_bit(1'b0, 1'b0, 1'b1, K_PLAIN); n <= n + 1'b1;
                    end else if (n == 8) begin
                        t_abort <= ({1'b0, left} + 9'd1 >= {1'b0, IBI_MAX});
                        put_bit(1'b0, 1'b0, 1'b1, K_TREAD); n <= n + 1'b1;
                    end else begin
                        ibi_data_valid <= 1; ibi_data <= rsh[7:0]; left <= left + 1'b1;
                        t_abort <= 0; n <= 0; op <= O_WAIT;
                        if (!cap || t_abort) begin f <= F_IBIEND; ibi_valid <= 1; end
                    end
                end
                F_IBIEND: begin
                    first_frame <= 0; n <= 0;
                    if (pending) begin
                        // keep the frame: a repeated START cannot be arbitrated,
                        // so a refused target cannot starve the waiting command
                        held <= 1; op <= O_WAIT; f <= F_GO;
                    end else begin
                        issue(O_STOP); held <= 0; f <= F_IDLE;
                    end
                end
                default: f <= F_IDLE;
                endcase
            end
        end
    end
endmodule
