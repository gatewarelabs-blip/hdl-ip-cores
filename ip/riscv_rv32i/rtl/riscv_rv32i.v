// -----------------------------------------------------------------------------
// riscv_rv32i : small multi-cycle RV32I processor core with one AXI4-Lite
// master port for instructions and data.
//
//  * The 32-bit integer base instruction set. FENCE is a no-operation.
//  * No CSRs, no interrupts. ECALL, EBREAK, an illegal instruction, a misaligned
//    access or a bus error stop the core: `halted` rises and `halt_cause` tells
//    why (numbers follow the RISC-V mcause codes). Only reset restarts it.
//  * Crash report: halt_pc is the instruction that stopped the core and
//    halt_value the illegal instruction word or the faulting address.
//  * One instruction at a time: fetch, decode, execute, (memory), write back.
//    With a memory that answers in one clock: 5 clocks, 7 for loads and stores.
//  * The retire_* outputs report every finished instruction (for tracing).
//
// Not certified for RISC-V compliance.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module riscv_rv32i #(
    parameter        TARGET   = "FPGA",        // "FPGA" or "ASIC" (no difference in this core)
    parameter [31:0] RESET_PC = 32'h0000_0000
) (
    input  wire        aclk,
    input  wire        aresetn,

    // AXI4-Lite master
    output wire [31:0] awaddr,
    output reg         awvalid,
    input  wire        awready,
    output reg  [31:0] wdata,
    output reg  [3:0]  wstrb,
    output reg         wvalid,
    input  wire        wready,
    input  wire [1:0]  bresp,
    input  wire        bvalid,
    output wire        bready,
    output wire [31:0] araddr,
    output reg         arvalid,
    input  wire        arready,
    input  wire [31:0] rdata,
    input  wire [1:0]  rresp,
    input  wire        rvalid,
    output wire        rready,

    output reg         halted,
    output reg  [3:0]  halt_cause,
    output wire [31:0] halt_pc,
    output reg  [31:0] halt_value,

    output reg         retire_valid,
    output reg  [31:0] retire_pc,
    output reg  [4:0]  retire_rd,      // 0 when no register is written
    output reg  [31:0] retire_data
);
    localparam [3:0] S_IF = 0, S_IFW = 1, S_DEC = 2, S_EX = 3, S_MEM = 4, S_MEMW = 5,
                     S_WB = 6, S_HALT = 7;
    localparam [6:0] OP_LUI = 7'h37, OP_AUIPC = 7'h17, OP_JAL = 7'h6F, OP_JALR = 7'h67,
                     OP_BRANCH = 7'h63, OP_LOAD = 7'h03, OP_STORE = 7'h23, OP_IMM = 7'h13,
                     OP_OP = 7'h33, OP_FENCE = 7'h0F, OP_SYSTEM = 7'h73;

    reg [3:0]  state;
    reg [31:0] pc, ir;
    reg        bus_is_data;       // the outstanding bus access belongs to a load / store

    // ---- register file (distributed RAM, x0 reads as zero) ----
    reg [31:0] rf [0:31];
    wire [4:0] rs1 = ir[19:15], rs2 = ir[24:20], rd = ir[11:7];
    wire [6:0] opc = ir[6:0], f7 = ir[31:25];
    wire [2:0] f3  = ir[14:12];

    reg [31:0] a, b_r, imm;       // operands latched in DECODE
    reg [31:0] imm_d;
    always @* begin
        case (opc)
            OP_STORE:         imm_d = {{21{ir[31]}}, ir[30:25], ir[11:7]};
            OP_BRANCH:        imm_d = {{20{ir[31]}}, ir[7], ir[30:25], ir[11:8], 1'b0};
            OP_LUI, OP_AUIPC: imm_d = {ir[31:12], 12'd0};
            OP_JAL:           imm_d = {{12{ir[31]}}, ir[19:12], ir[20], ir[30:21], 1'b0};
            default:          imm_d = {{21{ir[31]}}, ir[30:20]};
        endcase
    end

    // ---- legality ----
    reg legal;
    always @* begin
        case (opc)
            OP_LUI, OP_AUIPC, OP_JAL: legal = 1'b1;
            OP_JALR:   legal = (f3 == 3'b000);
            OP_BRANCH: legal = (f3 != 3'b010 && f3 != 3'b011);
            OP_LOAD:   legal = (f3 != 3'b011 && f3 != 3'b110 && f3 != 3'b111);
            OP_STORE:  legal = (f3 == 3'b000 || f3 == 3'b001 || f3 == 3'b010);
            OP_IMM:    legal = (f3 == 3'b001) ? (f7 == 7'h00) :
                               (f3 == 3'b101) ? (f7 == 7'h00 || f7 == 7'h20) : 1'b1;
            OP_OP:     legal = (f7 == 7'h00) || (f7 == 7'h20 && (f3 == 3'b000 || f3 == 3'b101));
            OP_FENCE:  legal = (f3 == 3'b000);
            OP_SYSTEM: legal = (ir == 32'h0000_0073 || ir == 32'h0010_0073);
            default:   legal = 1'b0;
        endcase
    end

    // ---- execute ----
    wire        is_op  = (opc == OP_OP);
    wire [31:0] op2    = (is_op || opc == OP_BRANCH) ? b_r : imm;
    wire        sub    = (is_op && f7[5]);
    wire [31:0] addsub = sub ? a - op2 : a + op2;
    wire        lt     = $signed(a) < $signed(op2);
    wire        ltu    = a < op2;
    wire [31:0] sll    = a << op2[4:0];
    wire [32:0] sr_in  = {f7[5] & a[31], a};
    wire [31:0] sr     = $signed(sr_in) >>> op2[4:0];

    reg [31:0] alu;
    always @* begin
        case (f3)
            3'b000:  alu = addsub;
            3'b001:  alu = sll;
            3'b010:  alu = {31'd0, lt};
            3'b011:  alu = {31'd0, ltu};
            3'b100:  alu = a ^ op2;
            3'b101:  alu = sr;
            3'b110:  alu = a | op2;
            default: alu = a & op2;
        endcase
    end

    reg take;
    always @* begin
        case (f3)
            3'b000:  take = (a == b_r);
            3'b001:  take = (a != b_r);
            3'b100:  take = lt;
            3'b101:  take = !lt;
            3'b110:  take = ltu;
            default: take = !ltu;
        endcase
    end

    wire [31:0] pc4      = pc + 32'd4;
    wire [31:0] pc_imm   = pc + imm;
    wire [31:0] mem_addr = a + imm;

    reg [31:0] res, maddr, target;
    reg        jump;              // next PC is `target`

    // ---- bus ----
    assign araddr = bus_is_data ? {maddr[31:2], 2'b00} : pc;
    assign awaddr = {maddr[31:2], 2'b00};
    assign rready = (state == S_IFW) || (state == S_MEMW && opc == OP_LOAD);
    assign bready = (state == S_MEMW && opc == OP_STORE);

    wire [31:0] rshift = rdata >> {maddr[1:0], 3'b000};
    reg [31:0] load_val;
    always @* begin
        case (f3)
            3'b000:  load_val = {{24{rshift[7]}}, rshift[7:0]};
            3'b001:  load_val = {{16{rshift[15]}}, rshift[15:0]};
            3'b100:  load_val = {24'd0, rshift[7:0]};
            3'b101:  load_val = {16'd0, rshift[15:0]};
            default: load_val = rdata;
        endcase
    end

    wire misaligned = (f3[1:0] == 2'b01 && mem_addr[0]) || (f3[1:0] == 2'b10 && mem_addr[1:0] != 2'b00);

    wire writes_rd = (opc == OP_LUI || opc == OP_AUIPC || opc == OP_JAL || opc == OP_JALR ||
                      opc == OP_LOAD || opc == OP_IMM || opc == OP_OP) && rd != 5'd0;

    wire rf_we = (state == S_WB) && writes_rd && !(jump && target[1]);
    always @(posedge aclk) begin
        if (rf_we) rf[rd] <= res;
    end

    assign halt_pc = pc;            // pc never advances past the failing instruction

    task stop(input [3:0] cause, input [31:0] value);
        begin
            state <= S_HALT; halted <= 1'b1; halt_cause <= cause; halt_value <= value;
        end
    endtask

    always @(posedge aclk) begin
        if (!aresetn) begin
            state <= S_IF; pc <= RESET_PC; bus_is_data <= 1'b0;
            arvalid <= 1'b0; awvalid <= 1'b0; wvalid <= 1'b0;
            halted <= 1'b0; halt_cause <= 4'd0; halt_value <= 32'd0; retire_valid <= 1'b0;
        end else begin
            retire_valid <= 1'b0;
            case (state)
                S_IF: begin
                    bus_is_data <= 1'b0;
                    if (arvalid && arready) begin arvalid <= 1'b0; state <= S_IFW; end
                    else arvalid <= 1'b1;
                end
                S_IFW: if (rvalid) begin
                    ir <= rdata;
                    if (rresp != 2'b00) stop(4'd1, pc);
                    else                state <= S_DEC;
                end
                S_DEC: begin
                    a     <= (rs1 == 5'd0) ? 32'd0 : rf[rs1];
                    b_r   <= (rs2 == 5'd0) ? 32'd0 : rf[rs2];
                    imm   <= imm_d;
                    state <= S_EX;
                end
                S_EX: begin
                    jump   <= (opc == OP_JAL) || (opc == OP_JALR) || (opc == OP_BRANCH && take);
                    target <= (opc == OP_JALR) ? {mem_addr[31:1], 1'b0} : pc_imm;
                    maddr  <= mem_addr;
                    case (opc)
                        OP_LUI:          res <= imm;
                        OP_AUIPC:        res <= pc_imm;
                        OP_JAL, OP_JALR: res <= pc4;
                        default:         res <= alu;
                    endcase
                    if (!legal)                 stop(4'd2, ir);
                    else if (opc == OP_SYSTEM)  stop(ir[20] ? 4'd3 : 4'd11, 32'd0);
                    else if (opc == OP_LOAD || opc == OP_STORE) begin
                        if (misaligned) stop(opc == OP_LOAD ? 4'd4 : 4'd6, mem_addr);
                        else begin
                            bus_is_data <= 1'b1;
                            state <= S_MEM;
                            if (opc == OP_LOAD) arvalid <= 1'b1;
                            else begin
                                awvalid <= 1'b1; wvalid <= 1'b1;
                                case (f3[1:0])
                                    2'b00:   begin wdata <= {4{b_r[7:0]}};  wstrb <= 4'b0001 << mem_addr[1:0]; end
                                    2'b01:   begin wdata <= {2{b_r[15:0]}}; wstrb <= mem_addr[1] ? 4'b1100 : 4'b0011; end
                                    default: begin wdata <= b_r;            wstrb <= 4'b1111; end
                                endcase
                            end
                        end
                    end else
                        state <= S_WB;
                end
                S_MEM: begin
                    if (opc == OP_LOAD) begin
                        if (arready) begin arvalid <= 1'b0; state <= S_MEMW; end
                    end else begin
                        if (awready) awvalid <= 1'b0;
                        if (wready)  wvalid  <= 1'b0;
                        if ((!awvalid || awready) && (!wvalid || wready)) state <= S_MEMW;
                    end
                end
                S_MEMW: begin
                    if (opc == OP_LOAD) begin
                        if (rvalid) begin
                            res <= load_val;
                            if (rresp != 2'b00) stop(4'd5, maddr);
                            else                state <= S_WB;
                        end
                    end else if (bvalid) begin
                        if (bresp != 2'b00) stop(4'd7, maddr);
                        else                state <= S_WB;
                    end
                end
                S_WB: begin
                    if (jump && target[1]) stop(4'd0, target);   // misaligned jump target
                    else begin
                        pc           <= jump ? target : pc4;
                        bus_is_data  <= 1'b0;
                        arvalid      <= 1'b1;
                        state        <= S_IF;
                        retire_valid <= 1'b1;
                        retire_pc    <= pc;
                        retire_rd    <= writes_rd ? rd : 5'd0;
                        retire_data  <= writes_rd ? res : 32'd0;
                    end
                end
                default: ;
            endcase
        end
    end
endmodule
