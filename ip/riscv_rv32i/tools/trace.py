#!/usr/bin/env python3
"""Run a program on the riscv_rv32i RTL and print what the hardware did, instruction by instruction.

usage:  python tools/trace.py program.hex [--max N]
program.hex: one 32-bit word per line (as for INIT_FILE). Needs Icarus Verilog.
Columns: clock at which the instruction finished, clocks it took, address, instruction, effect.
The run ends when the core halts (the crash report is printed) or after N instructions.
"""
import pathlib, subprocess, sys, tempfile

RTL = pathlib.Path(__file__).resolve().parent.parent / "rtl"
CAUSE = {0: "misaligned jump target", 1: "instruction bus error", 2: "illegal instruction", 3: "EBREAK",
         4: "misaligned load", 5: "load bus error", 6: "misaligned store", 7: "store bus error", 11: "ECALL"}


def sx(v, n):
    return v - (1 << n) if v >> (n - 1) & 1 else v


def disasm(i, pc):
    op, rd, f3, r1, r2, f7 = i & 127, i >> 7 & 31, i >> 12 & 7, i >> 15 & 31, i >> 20 & 31, i >> 25
    imm = sx(i >> 20, 12)
    x = lambda n: "x%d" % n
    if op in (0x37, 0x17):
        return "%s %s, 0x%x" % ("lui" if op == 0x37 else "auipc", x(rd), i >> 12)
    if op == 0x6F:
        off = sx((i >> 31) << 20 | (i >> 12 & 255) << 12 | (i >> 20 & 1) << 11 | (i >> 21 & 1023) << 1, 21)
        return "jal %s, 0x%x" % (x(rd), (pc + off) & 0xFFFFFFFF)
    if op == 0x67:
        return "jalr %s, %d(%s)" % (x(rd), imm, x(r1))
    if op == 0x63:
        off = sx((i >> 31) << 12 | (i >> 7 & 1) << 11 | (i >> 25 & 63) << 5 | (i >> 8 & 15) << 1, 13)
        name = ["beq", "bne", "?", "?", "blt", "bge", "bltu", "bgeu"][f3]
        return "%s %s, %s, 0x%x" % (name, x(r1), x(r2), (pc + off) & 0xFFFFFFFF)
    if op == 0x03:
        return "%s %s, %d(%s)" % (["lb", "lh", "lw", "?", "lbu", "lhu", "?", "?"][f3], x(rd), imm, x(r1))
    if op == 0x23:
        return "%s %s, %d(%s)" % (["sb", "sh", "sw", "?", "?", "?", "?", "?"][f3], x(r2), sx(f7 << 5 | rd, 12), x(r1))
    if op == 0x13:
        if f3 in (1, 5):
            return "%s %s, %s, %d" % ("slli" if f3 == 1 else "srai" if f7 else "srli", x(rd), x(r1), r2)
        return "%s %s, %s, %d" % (["addi", "", "slti", "sltiu", "xori", "", "ori", "andi"][f3], x(rd), x(r1), imm)
    if op == 0x33:
        name = ["add", "sll", "slt", "sltu", "xor", "srl", "or", "and"][f3]
        if f7 == 0x20:
            name = {"add": "sub", "srl": "sra"}.get(name, name)
        return "%s %s, %s, %s" % (name, x(rd), x(r1), x(r2))
    return {0x73: "ecall", 0x100073: "ebreak"}.get(i, "fence" if op == 0x0F else ".word 0x%08x" % i)


TB = r"""`timescale 1ns/1ps
module tb_trace;
    reg clk = 0, rstn = 0; always #5 clk = ~clk;
    wire halted, rv; wire [3:0] cause; wire [31:0] hpc, hval, rpc, rdata; wire [4:0] rrd;
    wire pav, pwv, prv; wire [31:0] paa, pwd;
    reg bv = 0, rr = 0;
    rv32i_system #(.AW(14), .INIT_FILE("prog.hex")) s (.aclk(clk), .aresetn(rstn),
        .p_awaddr(paa), .p_awvalid(pav), .p_awready(pav && !bv), .p_wdata(pwd), .p_wstrb(), .p_wvalid(pwv),
        .p_wready(pav && !bv), .p_bresp(2'b00), .p_bvalid(bv), .p_bready(), .p_araddr(), .p_arvalid(prv),
        .p_arready(prv && !rr), .p_rdata(32'd0), .p_rresp(2'b00), .p_rvalid(rr), .p_rready(),
        .halted(halted), .halt_cause(cause), .halt_pc(hpc), .halt_value(hval),
        .retire_valid(rv), .retire_pc(rpc), .retire_rd(rrd), .retire_data(rdata));
    integer cyc = 0, last = 0, n = 0;
    always @(posedge clk) begin bv <= pav && !bv; rr <= prv && !rr; end
    always @(negedge clk) if (rstn) begin
        cyc = cyc + 1;
        if (pav && !bv) $display("P %0d %h %h", cyc, paa, pwd);
        if (rv) begin $display("R %0d %0d %h %h %0d %h", cyc, cyc - last, rpc, s.u_ram.mem[rpc[15:2]], rrd, rdata); last = cyc; n = n + 1; end
        if (halted) begin $display("H %0d %h %h", cause, hpc, hval); $finish; end
        if (n >= MAXN) $finish;
    end
    initial begin repeat (3) @(negedge clk); rstn = 1; end
    initial begin #4000000; $finish; end
endmodule
"""


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    maxn = int(sys.argv[sys.argv.index("--max") + 1]) if "--max" in sys.argv else 100
    words = pathlib.Path(sys.argv[1]).read_text().split()
    with tempfile.TemporaryDirectory() as tmp:
        tmp = pathlib.Path(tmp)
        (tmp / "prog.hex").write_text("\n".join(words + ["00000000"] * (16384 - len(words))) + "\n")
        (tmp / "tb.v").write_text(TB.replace("MAXN", str(maxn)))
        files = [str(RTL / f) for f in ("riscv_rv32i.v", "rv32i_ram.v", "rv32i_system.v")]
        subprocess.run(["iverilog", "-g2012", "-o", "s.vvp", "tb.v", *files], cwd=tmp, check=True)
        out = subprocess.run(["vvp", "s.vvp"], cwd=tmp, capture_output=True, text=True, check=True).stdout
    print("%7s %4s  %-8s %-28s %s" % ("clock", "took", "address", "instruction", "effect"))
    for line in out.splitlines():
        p = line.split()
        if p[0] == "R":
            pc, ins, rd = int(p[3], 16), int(p[4], 16), int(p[5])
            print("%7s %4s  %08x %-28s %s" % (p[1], p[2], pc, disasm(ins, pc), "x%d = 0x%s" % (rd, p[6]) if rd else ""))
        elif p[0] == "P":
            print("%7s       peripheral write [0x%s] = 0x%s" % (p[1], p[2], p[3]))
        elif p[0] == "H":
            print("HALTED: %s at 0x%s, value 0x%s" % (CAUSE.get(int(p[1]), p[1]), p[2], p[3]))


if __name__ == "__main__":
    main()
