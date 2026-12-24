// -----------------------------------------------------------------------------
// dram_ctrl : command-level SDRAM / DDR-style controller front end with a generic
//             PHY-side command interface.
//
//  WHAT IT IS: the protocol and scheduling layer. It initialises the device
//  (PREA, 2 x REF, MRS), tracks the state of every bank (open row, ACT / PRE / write
//  recovery timers), issues ACT / RD / WR / PRE / REF commands only when all
//  programmed timing constraints are met, keeps the rows open between accesses
//  (open-page policy, row hits skip ACT/PRE) and refreshes every T_REFI clocks.
//
//  WHAT IT IS NOT: a PHY. The command bus, the data bus and the read-data sampling are
//  presented at CONTROLLER-CLOCK level: one command per clock, ONE DW-bit data word
//  per access (burst length 1). A real DDR2/DDR3/DDR4 interface needs a vendor PHY /
//  serdes (calibration, DQS capture, ODT, leveling) between this block and the pins;
//  that part is not provided. Verified in simulation against a behavioural SDRAM model
//  with timing checks only - never on hardware.
//
//  User interface: one request at a time.
//    req_valid & req_ready: accepted. req_we, req_addr = {row, bank, col},
//    req_wdata, req_be (byte enables, 1 = write that byte).
//    resp_valid + resp_rdata for reads. A write is complete when req_ready returns.
//
//  Command interface (all outputs registered, one command per clock):
//    {cmd_cs_n, cmd_ras_n, cmd_cas_n, cmd_we_n}: NOP 0111, ACT 0011, RD 0101, WR 0100,
//    PRE 0010, REF 0001, MRS 0000. cmd_ba bank, cmd_a address (row / column / A10 =
//    precharge-all / mode-register value). Column address uses A[COL_W-1:0] with A10
//    kept 0, so COL_W <= 10.
//    Write data (dq_o, dq_oe, dm active-high mask) is presented CWL clocks after the WR
//    command (CWL = 0: together with the command). Read data (dq_i) is sampled CL clocks
//    after the clock edge that samples the RD command.
//
//  Timing parameters are numbers of controller clocks (see the user guide for the datasheet
//  mapping): T_RCD, T_RP, T_RAS, T_RFC, T_WR, T_RRD, T_MRD, CL (>= 1), CWL (>= 0), T_REFI,
//  T_INIT (power-up wait). Mode register: CL in A[6:4], burst length 1 (A[2:0] = 0).
//
//  A planned ADVANCED edition would add bank-parallel scheduling with several requests in flight,
//  burst lengths 4/8 and DDR data pairing, auto-precharge policy options, ZQ/ODT
//  command support, run-time programmable timings and AXI4 front end.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module dram_ctrl #(
    parameter TARGET = "FPGA",
    parameter ROW_W  = 13,
    parameter BANK_W = 2,
    parameter COL_W  = 10,
    parameter DW     = 32,
    parameter T_RCD  = 3,
    parameter T_RP   = 3,
    parameter T_RAS  = 7,
    parameter T_RFC  = 10,
    parameter T_WR   = 3,
    parameter T_RRD  = 2,
    parameter T_MRD  = 2,
    parameter CL     = 3,
    parameter CWL    = 0,
    parameter T_REFI = 780,
    parameter T_INIT = 200
) (
    input  wire                 clk,
    input  wire                 rst,

    // user side
    input  wire                 req_valid,
    output wire                 req_ready,
    input  wire                 req_we,
    input  wire [ROW_W+BANK_W+COL_W-1:0] req_addr,
    input  wire [DW-1:0]        req_wdata,
    input  wire [DW/8-1:0]      req_be,
    output reg                  resp_valid,
    output reg  [DW-1:0]        resp_rdata,
    output wire                 init_done,

    // command / PHY side
    output reg                  cmd_cke,
    output reg                  cmd_cs_n,
    output reg                  cmd_ras_n,
    output reg                  cmd_cas_n,
    output reg                  cmd_we_n,
    output reg  [BANK_W-1:0]    cmd_ba,
    output reg  [((ROW_W > 11) ? ROW_W : 11)-1:0] cmd_a,
    output wire [DW-1:0]        dq_o,
    output wire                 dq_oe,
    output wire [DW/8-1:0]      dm,
    input  wire [DW-1:0]        dq_i
);
    localparam CAW = (ROW_W > 11) ? ROW_W : 11;
    localparam NB  = 1 << BANK_W;
    localparam DMW = DW / 8;

    // ---------------- state ----------------
    localparam S_RST = 4'd0, S_PREA = 4'd1, S_REF1 = 4'd2, S_REF2 = 4'd3, S_MRS = 4'd4, S_IDLE = 4'd5,
               S_SERVE = 4'd6, S_RDW = 4'd7, S_RFPRE = 4'd8, S_RFREF = 4'd9;
    reg [3:0]  st;
    reg [31:0] now;
    reg [31:0] ready_at;                  // earliest time of the next init / refresh command
    reg [31:0] glob_ready;                // no command before this time (after REF / MRS)
    reg [31:0] ref_cnt;
    reg [31:0] last_act;
    reg [31:0] rd_t;
    reg [31:0] wr_end;                    // earliest RD after a WR: write data fully stored (write-to-read turnaround)

    reg                 b_open   [0:NB-1];
    reg [ROW_W-1:0]     b_row    [0:NB-1];
    reg [31:0]          b_pre_t  [0:NB-1];     // time of last PRE (for T_RP)
    reg [31:0]          b_cas_ok [0:NB-1];     // earliest time for CAS (ACT + T_RCD)
    reg [31:0]          b_pre_ok [0:NB-1];     // earliest time for PRE (T_RAS / T_WR / read)

    // latched request
    reg                 l_we;
    reg [ROW_W-1:0]     l_row;
    reg [BANK_W-1:0]    l_bank;
    reg [COL_W-1:0]     l_col;
    reg [DW-1:0]        l_wdata;
    reg [DMW-1:0]       l_be;

    wire refresh_due = (ref_cnt >= T_REFI);
    assign req_ready = (st == S_IDLE) & ~refresh_due & ~rst;
    assign init_done = (st >= S_IDLE);

    // write data pipeline: stage CWL drives the pins
    reg [DW+DMW:0] dpipe [0:CWL];                 // {oe, ~be, data}
    assign dq_oe = dpipe[CWL][DW+DMW];
    assign dm    = dpipe[CWL][DW +: DMW];
    assign dq_o  = dpipe[CWL][DW-1:0];

    localparam MR_VALUE = (CL << 4);              // A[6:4] = CL, burst length 1

    integer i, k;
    reg        ok_all, any_open, issued;
    reg        cas_ok, pre_ok, act_ok;
    reg [31:0] pre_limit;

    task cmd_nop;      begin cmd_cs_n <= 1'b0; cmd_ras_n <= 1'b1; cmd_cas_n <= 1'b1; cmd_we_n <= 1'b1; end endtask
    task cmd_act(input [BANK_W-1:0] b, input [ROW_W-1:0] r);
        begin cmd_cs_n <= 1'b0; cmd_ras_n <= 1'b0; cmd_cas_n <= 1'b1; cmd_we_n <= 1'b1; cmd_ba <= b; cmd_a <= r; end endtask
    task cmd_cas(input we, input [BANK_W-1:0] b, input [COL_W-1:0] c);
        begin cmd_cs_n <= 1'b0; cmd_ras_n <= 1'b1; cmd_cas_n <= 1'b0; cmd_we_n <= ~we; cmd_ba <= b; cmd_a <= {{(CAW-COL_W){1'b0}}, c}; end endtask
    task cmd_pre(input [BANK_W-1:0] b, input all);
        begin cmd_cs_n <= 1'b0; cmd_ras_n <= 1'b0; cmd_cas_n <= 1'b1; cmd_we_n <= 1'b0; cmd_ba <= b; cmd_a <= all ? (1 << 10) : 0; end endtask
    task cmd_ref;      begin cmd_cs_n <= 1'b0; cmd_ras_n <= 1'b0; cmd_cas_n <= 1'b0; cmd_we_n <= 1'b1; end endtask
    task cmd_mrs;      begin cmd_cs_n <= 1'b0; cmd_ras_n <= 1'b0; cmd_cas_n <= 1'b0; cmd_we_n <= 1'b0; cmd_ba <= 0; cmd_a <= MR_VALUE; end endtask

    always @(posedge clk) begin
        resp_valid <= 1'b0;
        for (i = CWL; i > 0; i = i - 1) dpipe[i] <= dpipe[i-1];
        dpipe[0] <= 0;
        cmd_nop;
        if (rst) begin
            st <= S_RST; now <= 0; ready_at <= T_INIT; glob_ready <= 0; ref_cnt <= 0; last_act <= 0; rd_t <= 0; wr_end <= 0;
            cmd_cke <= 1'b1; cmd_ba <= 0; cmd_a <= 0;
            for (k = 0; k < NB; k = k + 1) begin b_open[k] <= 1'b0; b_row[k] <= 0; b_pre_t[k] <= 0; b_cas_ok[k] <= 0; b_pre_ok[k] <= 0; end
            for (k = 0; k <= CWL; k = k + 1) dpipe[k] <= 0;
            cmd_cs_n <= 1'b1;
        end else begin
            now     <= now + 1;
            ref_cnt <= ref_cnt + 1;
            case (st)
                // ---------------- initialisation ----------------
                S_RST:  if (now >= ready_at) st <= S_PREA;
                S_PREA: begin
                    cmd_pre(0, 1'b1); ready_at <= now + T_RP; st <= S_REF1;
                    for (k = 0; k < NB; k = k + 1) b_pre_t[k] <= now;
                end
                S_REF1: if (now >= ready_at) begin cmd_ref; ready_at <= now + T_RFC; st <= S_REF2; end
                S_REF2: if (now >= ready_at) begin cmd_ref; ready_at <= now + T_RFC; st <= S_MRS; end
                S_MRS:  if (now >= ready_at) begin
                    cmd_mrs; glob_ready <= now + T_MRD; st <= S_IDLE; ref_cnt <= 0;
                end

                // ---------------- idle: refresh or accept a request ----------------
                S_IDLE: begin
                    if (refresh_due) st <= S_RFPRE;
                    else if (req_valid) begin
                        l_we <= req_we; l_wdata <= req_wdata; l_be <= req_be;
                        l_col  <= req_addr[COL_W-1:0];
                        l_bank <= req_addr[COL_W +: BANK_W];
                        l_row  <= req_addr[COL_W+BANK_W +: ROW_W];
                        st <= S_SERVE;
                    end
                end

                // ---------------- serve the request ----------------
                S_SERVE: begin
                    cas_ok = b_open[l_bank] && (b_row[l_bank] == l_row) && (now >= b_cas_ok[l_bank]) && (now >= glob_ready) && (l_we || now >= wr_end);
                    pre_ok = b_open[l_bank] && (b_row[l_bank] != l_row) && (now >= b_pre_ok[l_bank]) && (now >= glob_ready);
                    act_ok = !b_open[l_bank] && (now >= b_pre_t[l_bank] + T_RP) && (now >= last_act + T_RRD) && (now >= glob_ready);
                    if (cas_ok) begin
                        cmd_cas(l_we, l_bank, l_col);
                        if (l_we) begin
                            dpipe[0] <= {1'b1, ~l_be, l_wdata};
                            wr_end <= now + CWL + 1;
                            pre_limit = now + CWL + 1 + T_WR;
                            if (pre_limit > b_pre_ok[l_bank]) b_pre_ok[l_bank] <= pre_limit;
                            st <= S_IDLE;
                        end else begin
                            if (now + 1 > b_pre_ok[l_bank]) b_pre_ok[l_bank] <= now + 1;
                            rd_t <= now; st <= S_RDW;
                        end
                    end else if (pre_ok) begin
                        cmd_pre(l_bank, 1'b0);
                        b_open[l_bank] <= 1'b0; b_pre_t[l_bank] <= now;
                    end else if (act_ok) begin
                        cmd_act(l_bank, l_row);
                        b_open[l_bank] <= 1'b1; b_row[l_bank] <= l_row;
                        b_cas_ok[l_bank] <= now + T_RCD; b_pre_ok[l_bank] <= now + T_RAS;
                        last_act <= now;
                    end
                end
                S_RDW: if (now == rd_t + 1 + CL) begin
                    resp_rdata <= dq_i; resp_valid <= 1'b1; st <= S_IDLE;
                end

                // ---------------- refresh ----------------
                S_RFPRE: begin
                    ok_all = (now >= glob_ready);
                    for (k = 0; k < NB; k = k + 1) if (b_open[k] && now < b_pre_ok[k]) ok_all = 1'b0;
                    if (ok_all) begin
                        cmd_pre(0, 1'b1);
                        for (k = 0; k < NB; k = k + 1) begin b_open[k] <= 1'b0; b_pre_t[k] <= now; end
                        ready_at <= now + T_RP; st <= S_RFREF;
                    end
                end
                S_RFREF: if (now >= ready_at) begin
                    cmd_ref; glob_ready <= now + T_RFC; ref_cnt <= 0; st <= S_IDLE;
                end
                default: st <= S_IDLE;
            endcase
        end
    end
endmodule
