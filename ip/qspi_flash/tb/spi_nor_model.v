// -----------------------------------------------------------------------------
// spi_nor_model : behavioural SPI NOR flash for simulation only.
// Written from public datasheet descriptions; it is NOT a vendor model.
// Covers the commands this controller uses, with output delay (tCLQV/tCLQX),
// shortened busy times and erase/program suspend.  `violations` counts things a
// real device would not accept.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module spi_nor_model #(
    parameter SIZE   = 262144,
    parameter QE_INIT = 0,
    parameter real TCLQV = 6.0,
    parameter real TCLQX = 1.5,
    parameter T_PP = 3000, T_SE = 12000, T_BE = 24000, T_CE = 60000, T_W = 1000, T_SUS = 1500   // ns
) (
    input wire sck,
    input wire cs_n,
    inout wire [3:0] io
);
    localparam F_CMD = 0, F_ADDR = 1, F_MODE = 2, F_DUMMY = 3, F_OUT = 4, F_IN = 5, F_END = 6, F_IGN = 7;
    reg [7:0]  mem [0:SIZE-1];
    reg [7:0]  sfdp [0:255];
    reg [7:0]  buf_ [0:255];
    reg [3:0]  drv = 4'h0, oe = 4'h0;
    assign io[0] = oe[0] ? drv[0] : 1'bz;
    assign io[1] = oe[1] ? drv[1] : 1'bz;
    assign io[2] = oe[2] ? drv[2] : 1'bz;
    assign io[3] = oe[3] ? drv[3] : 1'bz;

    reg        wel = 0, busy = 0, sus = 0, qe = QE_INIT, a4 = 0, cont = 0;
    reg [7:0]  cont_cmd, cmd;
    reg [31:0] sr, addr, op_addr;
    integer    ph, n, need, lanes, dummy, abytes, nin, obit, violations = 0;
    integer    op_kind, op_n, t_left, sus_left = 0, i;
    integer    n_suspend = 0, n_resume = 0, n_cont = 0, n_cmds = 0;
    reg [7:0]  obyte;
    realtime   t_rise_cs = 0, t_rise_sck = 0;

    initial begin
        for (i = 0; i < SIZE; i = i + 1) mem[i] = 8'hFF;
        for (i = 0; i < 256; i = i + 1) sfdp[i] = 8'hFF;
        {sfdp[3], sfdp[2], sfdp[1], sfdp[0]} = 32'h50444653;          // "SFDP"
        sfdp[4] = 8'h06; sfdp[5] = 8'h01; sfdp[6] = 8'h00;
        sfdp[8] = 8'h00; sfdp[11] = 8'h10; sfdp[12] = 8'h80; sfdp[13] = 0; sfdp[14] = 0;
        {sfdp[131], sfdp[130], sfdp[129], sfdp[128]} = 32'hFFF920E5;  // basic table, word 1
        {sfdp[135], sfdp[134], sfdp[133], sfdp[132]} = SIZE * 8 - 1;  // density in bits - 1
        {sfdp[139], sfdp[138], sfdp[137], sfdp[136]} = 32'h6B08EB44;
    end

    function quad_needs_qe; input [7:0] c;
        quad_needs_qe = (c == 8'h6B || c == 8'hEB || c == 8'h32 || c == 8'hEC);
    endfunction

    task viol; input [255:0] why;
        begin violations = violations + 1; if (violations < 8) $display("FLASH MODEL violation at %0t: %0s (cmd %h)", $time, why, cmd); end
    endtask

    // set up what follows the command byte
    task decode;
        begin
            abytes = a4 ? 4 : 3;
            dummy = 0; need = 0;
            if (cmd == 8'h13 || cmd == 8'h0C || cmd == 8'hEC || cmd == 8'h12 || cmd == 8'h21 || cmd == 8'hDC) abytes = 4;
            if (busy && !(cmd == 8'h05 || cmd == 8'h35 || cmd == 8'h75 || cmd == 8'h7A || cmd == 8'hFF)) begin viol("command while busy"); ph = F_IGN; end
            else if (quad_needs_qe(cmd) && !qe) begin viol("quad command with QE = 0"); ph = F_IGN; end
            else case (cmd)
                8'h03, 8'h13, 8'h0B, 8'h0C, 8'h3B, 8'h6B, 8'hBB, 8'hEB, 8'hEC,
                8'h02, 8'h12, 8'h32, 8'h20, 8'h21, 8'h52, 8'hD8, 8'hDC: begin ph = F_ADDR; lanes = (cmd == 8'hBB) ? 2 : (cmd == 8'hEB || cmd == 8'hEC) ? 4 : 1; end
                8'h5A: begin ph = F_ADDR; lanes = 1; abytes = 3; end
                8'h05, 8'h35, 8'h9F: begin ph = F_OUT; lanes = 1; obit = 0; nin = 0; end
                8'h31, 8'h01: begin ph = F_IN; lanes = 1; nin = 0; end
                default: ph = F_END;
            endcase
            n = 0; sr = 0;
        end
    endtask

    task after_addr;
        begin
            n = 0; sr = 0; obit = 0; nin = 0;
            case (cmd)
                8'h03, 8'h13:        begin ph = F_OUT; lanes = 1; end
                8'h0B, 8'h0C, 8'h5A: begin ph = F_DUMMY; dummy = 8; end
                8'h3B:               begin ph = F_DUMMY; dummy = 8; end
                8'h6B:               begin ph = F_DUMMY; dummy = 8; end
                8'hBB, 8'hEB, 8'hEC: ph = F_MODE;
                8'h02, 8'h12:        begin ph = F_IN; lanes = 1; end
                8'h32:               begin ph = F_IN; lanes = 4; end
                default:             ph = F_END;
            endcase
        end
    endtask

    task data_lanes;
        lanes = (cmd == 8'h3B || cmd == 8'hBB) ? 2 : (cmd == 8'h6B || cmd == 8'hEB || cmd == 8'hEC) ? 4 : 1;
    endtask

    function in_region; input [31:0] a;          // address belongs to the suspended operation
        case (op_kind)
            1: in_region = (a[31:8]  == op_addr[31:8]);
            2: in_region = (a[31:12] == op_addr[31:12]);
            3: in_region = (a[31:15] == op_addr[31:15]);
            4: in_region = (a[31:16] == op_addr[31:16]);
            default: in_region = 0;
        endcase
    endfunction

    function [7:0] out_byte; input integer k;
        case (cmd)
            8'h05: out_byte = {6'h0, wel, busy};
            8'h35: out_byte = {sus, 5'h0, qe, 1'b0};
            8'h9F: out_byte = (k % 3 == 0) ? 8'hEF : (k % 3 == 1) ? 8'h40 : 8'h12;
            8'h5A: out_byte = sfdp[(addr + k) % 256];
            default: out_byte = (sus && in_region((addr + k) % SIZE)) ? 8'hxx : mem[(addr + k) % SIZE];
        endcase
    endfunction

    always @(negedge cs_n) begin
        if ($realtime - t_rise_cs < 10.0 && t_rise_cs != 0) viol("cs high time too short");
        n = 0; sr = 0; nin = 0; obit = 0;
        if (cont) begin cmd = cont_cmd; decode; n_cont = n_cont + 1; end
        else begin ph = F_CMD; lanes = 1; end
    end

    always @(posedge sck) begin
        if (t_rise_sck != 0 && !cs_n && $realtime - t_rise_sck < 7.5) viol("sck above 133 MHz");
        t_rise_sck = $realtime;
        if (!cs_n) begin
            case (lanes) 1: sr = {sr[30:0], io[0]}; 2: sr = {sr[29:0], io[1:0]}; default: sr = {sr[27:0], io[3:0]}; endcase
            case (ph)
                F_CMD: begin n = n + 1; if (n == 8) begin cmd = sr[7:0]; n_cmds = n_cmds + 1; decode; end end
                F_ADDR: begin n = n + lanes; if (n == 8 * abytes) begin addr = (abytes == 4) ? sr : {8'h0, sr[23:0]}; after_addr; end end
                F_MODE: begin n = n + lanes; if (n == 8) begin
                            cont = (sr[5:4] == 2'b10); cont_cmd = cmd; n = 0;
                            if (cmd == 8'hBB) begin ph = F_OUT; data_lanes; obit = 0; end
                            else begin ph = F_DUMMY; dummy = 4; end
                        end end
                F_DUMMY: begin n = n + 1; if (n == dummy) begin ph = F_OUT; data_lanes; obit = 0; end end
                F_IN: begin n = n + lanes; if (n == 8) begin buf_[(addr[7:0] + nin) % 256] = sr[7:0]; if (nin < 2) op_byte(nin, sr[7:0]); nin = nin + 1; n = 0; end end
                default: ;
            endcase
        end
    end

    reg [7:0] wsr0, wsr1;
    task op_byte; input integer k; input [7:0] v; if (k == 0) wsr0 = v; else wsr1 = v; endtask

    always @(negedge sck) if (!cs_n && ph == F_OUT) begin
        if (obit % 8 == 0) obyte = out_byte(obit / 8);
        drv <= #(TCLQX) 4'hx;
        case (lanes)
            1: begin oe <= 4'b0010; drv <= #(TCLQV) {2'bxx, obyte[7 - (obit % 8)], 1'bx}; obit = obit + 1; end
            2: begin oe <= 4'b0011; drv <= #(TCLQV) {2'bxx, obyte[7 - (obit % 8)], obyte[6 - (obit % 8)]}; obit = obit + 2; end
            default: begin oe <= 4'b1111; drv <= #(TCLQV) (obit % 8 == 0) ? obyte[7:4] : obyte[3:0]; obit = obit + 4; end
        endcase
    end

    always @(posedge cs_n) begin
        t_rise_cs = $realtime;
        oe <= #3 4'h0;
        if (ph == F_END || ph == F_ADDR || ph == F_IN) case (cmd)
            8'h06: if (ph == F_END) wel = 1;
            8'h04: if (ph == F_END) wel = 0;
            8'hB7: a4 = 1;
            8'hE9: a4 = 0;
            8'h02, 8'h12, 8'h32: if (ph == F_IN && n == 0 && nin > 0) start_op(1, T_PP);
            8'h20, 8'h21: if (ph == F_END) start_op(2, T_SE);
            8'h52:        if (ph == F_END) start_op(3, T_BE);
            8'hD8, 8'hDC: if (ph == F_END) start_op(4, T_BE);
            8'hC7, 8'h60: start_op(5, T_CE);
            8'h31, 8'h01: if (nin > 0 && n == 0) start_op(6, T_W);
            8'h75: if (busy && !sus && op_kind <= 4) begin sus_left = T_SUS; n_suspend = n_suspend + 1; end
            8'h7A: if (sus && !busy) begin sus = 0; busy = 1; n_resume = n_resume + 1; end
            default: ;
        endcase
        ph = F_END;
    end

    task start_op; input integer kind; input integer dur;
        begin
            if (!wel) viol("write without write enable");
            else if (sus) viol("program/erase while suspended");
            else begin op_kind = kind; op_addr = addr % SIZE; op_n = nin; t_left = dur; busy = 1; end
        end
    endtask

    integer k, base, len;
    always #100 if (busy) begin
        if (sus_left > 0) begin
            sus_left = sus_left - 100;
            if (sus_left <= 0) begin busy = 0; sus = 1; end
        end else begin
            t_left = t_left - 100;
            if (t_left <= 0) begin
                case (op_kind)
                    1: begin base = op_addr & ~255;
                             for (k = 0; k < (op_n > 256 ? 256 : op_n); k = k + 1) mem[base + ((op_addr + k) & 255)] = mem[base + ((op_addr + k) & 255)] & buf_[(op_addr + k) & 255];
                       end
                    2, 3, 4: begin
                             len = (op_kind == 2) ? 4096 : (op_kind == 3) ? 32768 : 65536;
                             base = op_addr - (op_addr % len);
                             for (k = 0; k < len; k = k + 1) mem[base + k] = 8'hFF;
                       end
                    5: for (k = 0; k < SIZE; k = k + 1) mem[k] = 8'hFF;
                    6: if (cmd_w == 8'h31) qe = wsr0[1]; else if (two_w) qe = wsr1[1];
                    default: ;
                endcase
                busy = 0; wel = 0;
            end
        end
    end

    // status-write details, held for the busy period (status polls overwrite cmd and nin)
    reg [7:0] cmd_w; reg two_w;
    always @(posedge busy) if (op_kind == 6) begin cmd_w = cmd; two_w = (nin > 1); end
endmodule
