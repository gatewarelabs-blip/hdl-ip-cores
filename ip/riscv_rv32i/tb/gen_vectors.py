#!/usr/bin/env python3
"""Write tb/rv32i_vectors.v: test programs plus the results the reference model expects.

usage (from the ip folder or anywhere):  python tb/gen_vectors.py
The generated file is checked in, so running the tests needs no Python step.
"""
import pathlib, random
from rv32i_model import Asm, Model, ALL, R_OPS, I_OPS, SHIFTS, BRANCH, LOADS, STORES, MASK, sx

HERE = pathlib.Path(__file__).resolve().parent
DATA = 0x8000            # data area 0x8000..0x8FFF (compared word by word at the end)
DWORDS = 1024
BASE = DATA + 0x800      # x3 points at the middle of the data area
CORNERS = [0, 1, 0xFFFFFFFF, 0x7FFFFFFF, 0x80000000, 5, 31, 0x12345678, 0xFEDCBA98]


def start(seed):
    a, r = Asm(), random.Random(seed)
    for i in range(1, 32):
        a.op("addi", i, 0, 0)
    a.li(3, BASE)
    return a, r


class Sink:
    """stores results one after another in the data area"""
    def __init__(self, a):
        self.a, self.off = a, -2048

    def put(self, reg):
        self.a.op("sw", reg, 3, self.off)
        self.off = -2048 if self.off >= 2040 else self.off + 4


def prog_alu_reg():
    a, _ = start(1)
    s = Sink(a)
    for x in CORNERS:
        a.li(5, x)
        for y in CORNERS:
            a.li(6, y)
            for m in R_OPS:
                a.op(m, 7, 5, 6); s.put(7)
    a.op("add", 0, 5, 6); a.op("add", 8, 0, 0); s.put(8)       # x0 stays zero
    a.op("ecall")
    return a


def prog_alu_imm():
    a, _ = start(2)
    s = Sink(a)
    for x in CORNERS:
        a.li(5, x)
        for imm in (0, 1, -1, 2047, -2048, 0x555):
            for m in I_OPS:
                a.op(m, 7, 5, imm); s.put(7)
        for sh in (0, 1, 4, 16, 30, 31):
            for m in SHIFTS:
                a.op(m, 7, 5, sh); s.put(7)
    for v in (0, 1, 0x80000, 0xFFFFF, 0x12345):
        a.op("lui", 9, v); s.put(9)
        a.op("auipc", 9, v); s.put(9)
    a.op("fence")
    a.op("ecall")
    return a


def prog_branch():
    a, _ = start(3)
    s = Sink(a)
    for x in CORNERS:
        for y in CORNERS:
            a.li(5, x); a.li(6, y); a.li(7, 0)
            for bit, m in enumerate(BRANCH):
                skip = a.new_label()
                a.op(m, 5, 6, skip)
                a.op("ori", 7, 7, 1 << bit)          # runs only when not taken
                a.label(skip)
            s.put(7)
    # backward branches
    for m, start_v, step, limit in (("bne", 0, 1, 5), ("blt", -4, 1, 3), ("bge", 6, -1, 0),
                                    ("bltu", 0, 2, 9), ("bgeu", 8, -1, 3)):
        a.li(5, start_v); a.li(6, limit); a.li(7, 0)
        top = a.new_label(); a.label(top)
        a.op("addi", 7, 7, 1); a.op("addi", 5, 5, step)
        a.op(m, 5, 6, top)
        s.put(7)
    a.li(5, 0); a.li(7, 0)
    top = a.new_label(); a.label(top)
    a.op("addi", 7, 7, 1); a.op("addi", 5, 5, 1); a.op("slti", 8, 5, 4)
    a.op("beq", 8, 0, "out")
    a.op("beq", 0, 0, top)
    a.label("out")
    s.put(7)
    a.op("ecall")
    return a


def prog_jump():
    a, _ = start(4)
    s = Sink(a)
    a.op("jal", 1, "f1"); s.put(10); s.put(1)
    a.la(5, "f2"); a.op("jalr", 1, 5, 0); s.put(11); s.put(1)
    a.la(5, "f2", 16); a.op("jalr", 1, 5, -16); s.put(11)              # negative offset
    a.la(5, "f2", 1); a.op("jalr", 1, 5, 0); s.put(11)                 # bit 0 is ignored
    a.la(1, "f2"); a.op("jalr", 1, 1, 0); s.put(1)                     # rd == rs1
    a.op("jal", 0, "end")
    a.label("f1"); a.op("addi", 10, 10, 111); a.op("jalr", 0, 1, 0)
    a.label("f2"); a.op("addi", 11, 11, 7); a.op("jalr", 0, 1, 0)
    a.label("end")
    a.op("jal", 12, "back_setup")
    a.label("back"); a.op("jal", 0, "done")
    a.label("back_setup"); a.op("jal", 13, "back")                     # backward jal
    a.label("done"); s.put(12); s.put(13)
    a.op("ecall")
    return a


def prog_mem():
    a, r = start(5)
    s = Sink(a)
    s.off = 0                                                           # results in the upper half
    for i in range(16):
        a.li(5, r.getrandbits(32) | (0x80808080 if i % 3 == 0 else 0))
        a.op("sw", 5, 3, -2048 + 4 * i)
    for i in range(0, 64, 1):
        for m in LOADS:
            size = 1 << (LOADS[m] & 3)
            if i % size == 0:
                a.op(m, 7, 3, -2048 + i); a.op("sw", 7, 3, s.off); s.off += 4
                if s.off > 2040:
                    s.off = 0
    for i in range(0, 48):
        for m in STORES:
            size = 1 << STORES[m]
            if i % size == 0:
                a.li(6, r.getrandbits(32)); a.op(m, 6, 3, -1024 + i)
                a.op("lw", 7, 3, -1024 + (i & ~3)); a.op("sw", 7, 3, s.off); s.off += 4
                if s.off > 2040:
                    s.off = 0
    a.op("lw", 0, 3, -2048)                                            # load to x0
    a.op("lw", 9, 3, -2048); a.op("add", 10, 9, 9); a.op("sw", 10, 3, 2044)   # load then use
    a.op("ecall")
    return a


def prog_random(seed, n=260):
    a, r = start(seed)
    for i in range(5, 32):
        a.li(i, r.getrandbits(32))
    reg = lambda: r.choice(range(5, 32))
    src = lambda: r.choice(list(range(5, 32)) + [0, 3])
    recent = [5, 6, 7]

    def rs():      # prefer recently written registers: more data hazards
        return r.choice(recent) if r.random() < 0.5 else src()

    def simple():
        k, d = r.random(), reg()
        if k < 0.35:
            a.op(r.choice(list(R_OPS)), d, rs(), rs())
        elif k < 0.55:
            a.op(r.choice(list(I_OPS)), d, rs(), r.randrange(-2048, 2048))
        elif k < 0.63:
            a.op(r.choice(list(SHIFTS)), d, rs(), r.randrange(32))
        elif k < 0.67:
            a.op(r.choice(["lui", "auipc"]), d, r.getrandbits(20))
        elif k < 0.84:
            m = r.choice(list(LOADS)); size = 1 << (LOADS[m] & 3)
            a.op(m, d, 3, r.randrange(-64, 64) // size * size)
        else:
            m = r.choice(list(STORES)); size = 1 << STORES[m]
            a.op(m, rs(), 3, r.randrange(-64, 64) // size * size)
            return
        recent.append(d)
        del recent[0]

    while len(a.code) < n + 90:
        k = r.random()
        if k < 0.80:
            simple()
        elif k < 0.90:                                   # forward branch
            lab = a.new_label()
            a.op(r.choice(list(BRANCH)), rs(), rs(), lab)
            for _ in range(r.randrange(1, 5)):
                simple()
            a.label(lab)
        elif k < 0.94:                                   # forward jal / jalr
            lab = a.new_label()
            if r.random() < 0.5:
                a.op("jal", reg(), lab)
            else:
                a.la(4, lab); a.op("jalr", reg(), 4, 0)
            for _ in range(r.randrange(1, 4)):
                simple()
            a.label(lab)
        else:                                            # short loop
            top = a.new_label()
            a.op("addi", 4, 0, r.randrange(1, 6))
            a.label(top)
            for _ in range(r.randrange(1, 5)):
                simple()
            a.op("addi", 4, 4, -1)
            a.op("bne", 4, 0, top)
    for i in range(5, 32):
        a.op("sw", i, 3, -512 + 4 * i)
    a.op("ecall")
    return a


def prog_trap(kind):
    a, _ = start(100 + kind)
    a.li(5, 0x1234); a.op("sw", 5, 3, 0)
    if kind == 0:   a.li(6, 0x102); a.op("jalr", 1, 6, 0)          # misaligned target
    elif kind == 1: a.op("ebreak")
    elif kind == 2: a.word(0xFFFFFFFF)                             # illegal
    elif kind == 3: a.op("lw", 7, 3, 2)
    elif kind == 4: a.op("sh", 5, 3, 1)
    elif kind == 5: a.word(0x02B50533)                             # MUL: not in the base set
    elif kind == 6: a.word(0x30002573)                             # CSR read: not supported
    elif kind == 7: a.op("lh", 7, 3, 1)
    elif kind == 8: a.op("sw", 5, 3, 2)
    elif kind == 9: a.li(6, 0x40000010); a.op("lw", 7, 6, 0)      # bus error on a load
    elif kind == 10: a.li(6, 0x40000020); a.op("sw", 5, 6, 0)     # bus error on a store
    elif kind == 11: a.li(6, 0x40000000); a.op("jalr", 1, 6, 0)   # bus error on a fetch
    a.op("sw", 0, 3, 0)                                            # must never run
    a.op("ecall")
    return a


def main():
    progs = [("alu_reg", prog_alu_reg()), ("alu_imm", prog_alu_imm()), ("branch", prog_branch()),
             ("jump", prog_jump()), ("memory", prog_mem())]
    progs += [("random%d" % i, prog_random(1000 + i)) for i in range(24)]
    progs += [("trap%d" % i, prog_trap(i)) for i in range(12)]
    used = set()
    code, trace, data, table = [], [], [], []
    for name, a in progs:
        words = a.build()
        assert len(words) * 4 < DATA, (name, len(words))
        m = Model(words)
        cause = m.run()
        used |= m.used
        table.append((name, len(code), len(words), len(trace), len(m.trace), len(data), cause, m.pc, m.halt_value))
        code += words
        trace += m.trace
        data += m.mem[DATA // 4: DATA // 4 + DWORDS]
    missing = set(ALL) - used
    assert not missing, "instructions never executed: %s" % missing

    o = ["// generated by gen_vectors.py - do not edit",
         "// %d programs, %d instructions assembled, %d instructions executed" % (len(table), len(code), len(trace)),
         "// all %d RV32I mnemonics are executed" % len(ALL),
         "`timescale 1ns/1ps",
         "module rv32i_vectors;",
         "    localparam NPROG = %d, DWORDS = %d;" % (len(table), DWORDS),
         "    reg [31:0] code  [0:%d];" % (len(code) - 1),
         "    reg [71:0] trace [0:%d];   // pc, rd, value" % (len(trace) - 1),
         "    reg [31:0] data  [0:%d];" % (len(data) - 1)]
    for f in ("c_off", "c_len", "t_off", "t_len", "d_off", "cause", "stop_pc", "stop_val"):
        o.append("    reg [31:0] %s [0:NPROG-1];" % f)
    o.append("    integer i;")
    o.append("    initial begin")
    o.append("        for (i = 0; i < %d; i = i + 1) data[i] = 32'h0;" % len(data))
    for k, t in enumerate(table):
        o.append("        c_off[%d]=%d; c_len[%d]=%d; t_off[%d]=%d; t_len[%d]=%d; d_off[%d]=%d; cause[%d]=%d; stop_pc[%d]=32'h%x; stop_val[%d]=32'h%x;  // %s"
                 % (k, t[1], k, t[2], k, t[3], k, t[4], k, t[5], k, t[6], k, t[7], k, t[8], t[0]))
    o.append("    end")

    def block(label, lines):
        for n in range(0, len(lines), 4000):
            o.append("    initial begin : %s%d" % (label, n // 4000))
            o.append("        #0;")
            o.extend("        " + x for x in lines[n:n + 4000])
            o.append("    end")

    block("c", ["code[%d]=32'h%08x;" % (i, w) for i, w in enumerate(code)])
    block("t", ["trace[%d]=72'h%08x%02x%08x;" % (i, p, rd, v) for i, (p, rd, v) in enumerate(trace)])
    block("d", ["data[%d]=32'h%08x;" % (i, w) for i, w in enumerate(data) if w])
    o.append("endmodule")
    (HERE / "rv32i_vectors.v").write_text("\n".join(o) + "\n", encoding="utf-8")
    print(len(table), "programs,", len(code), "words,", len(trace), "executed instructions")


if __name__ == "__main__":
    main()
