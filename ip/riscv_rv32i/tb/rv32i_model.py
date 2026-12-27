"""Small RV32I assembler and reference model used to build the test vectors.

Written for this test bench from the instruction set definition; it is deliberately
simple so that it can be read next to the RTL. It is not a compliance suite.
"""
MASK = 0xFFFFFFFF


def sx(v, bits):
    v &= (1 << bits) - 1
    return v - (1 << bits) if v >> (bits - 1) else v


def s32(v):
    return sx(v, 32)


R_OPS = {"add": (0, 0x00), "sub": (0, 0x20), "sll": (1, 0), "slt": (2, 0), "sltu": (3, 0),
         "xor": (4, 0), "srl": (5, 0), "sra": (5, 0x20), "or": (6, 0), "and": (7, 0)}
I_OPS = {"addi": 0, "slti": 2, "sltiu": 3, "xori": 4, "ori": 6, "andi": 7}
SHIFTS = {"slli": (1, 0), "srli": (5, 0), "srai": (5, 0x20)}
BRANCH = {"beq": 0, "bne": 1, "blt": 4, "bge": 5, "bltu": 6, "bgeu": 7}
LOADS = {"lb": 0, "lh": 1, "lw": 2, "lbu": 4, "lhu": 5}
STORES = {"sb": 0, "sh": 1, "sw": 2}
ALL = (list(R_OPS) + list(I_OPS) + list(SHIFTS) + list(BRANCH) + list(LOADS) + list(STORES)
       + ["lui", "auipc", "jal", "jalr", "fence", "ecall", "ebreak"])


def enc_i(imm, rs1, f3, rd, op):
    return ((imm & 0xFFF) << 20) | (rs1 << 15) | (f3 << 12) | (rd << 7) | op


def enc_r(f7, rs2, rs1, f3, rd, op):
    return (f7 << 25) | (rs2 << 20) | (rs1 << 15) | (f3 << 12) | (rd << 7) | op


def enc_s(imm, rs2, rs1, f3):
    return enc_r((imm >> 5) & 0x7F, rs2, rs1, f3, imm & 0x1F, 0x23)


def enc_b(off, rs2, rs1, f3):
    assert -4096 <= off < 4096 and not off & 1, off
    return ((((off >> 12) & 1) << 31) | (((off >> 5) & 0x3F) << 25) | (rs2 << 20) | (rs1 << 15) | (f3 << 12)
            | (((off >> 1) & 0xF) << 8) | (((off >> 11) & 1) << 7) | 0x63)


def enc_j(off, rd):
    return ((((off >> 20) & 1) << 31) | (((off >> 1) & 0x3FF) << 21) | (((off >> 11) & 1) << 20)
            | (((off >> 12) & 0xFF) << 12) | (rd << 7) | 0x6F)


class Asm:
    """Two-pass assembler: every entry is a word or a function(address, labels)."""

    def __init__(self):
        self.code, self.labels, self.uid = [], {}, 0

    def here(self):
        return 4 * len(self.code)

    def label(self, name):
        self.labels[name] = self.here()

    def new_label(self):
        self.uid += 1
        return "L%d" % self.uid

    def word(self, w):
        self.code.append(w)

    def op(self, m, *a):
        if m in R_OPS:
            f3, f7 = R_OPS[m]; rd, r1, r2 = a
            self.word(enc_r(f7, r2, r1, f3, rd, 0x33))
        elif m in I_OPS:
            rd, r1, imm = a
            self.word(enc_i(imm, r1, I_OPS[m], rd, 0x13))
        elif m in SHIFTS:
            f3, f7 = SHIFTS[m]; rd, r1, sh = a
            self.word(enc_r(f7, sh & 31, r1, f3, rd, 0x13))
        elif m in LOADS:
            rd, r1, imm = a
            self.word(enc_i(imm, r1, LOADS[m], rd, 0x03))
        elif m in STORES:
            r2, r1, imm = a
            self.word(enc_s(imm, r2, r1, STORES[m]))
        elif m in BRANCH:
            r1, r2, lab = a
            self.code.append(lambda pc, L, r1=r1, r2=r2, lab=lab, f3=BRANCH[m]: enc_b(L[lab] - pc, r2, r1, f3))
        elif m == "jal":
            rd, lab = a
            self.code.append(lambda pc, L, rd=rd, lab=lab: enc_j(L[lab] - pc, rd))
        elif m == "jalr":
            rd, r1, imm = a
            self.word(enc_i(imm, r1, 0, rd, 0x67))
        elif m in ("lui", "auipc"):
            rd, imm20 = a
            self.word(((imm20 & 0xFFFFF) << 12) | (rd << 7) | (0x37 if m == "lui" else 0x17))
        elif m == "fence":
            self.word(0x0FF0000F)
        elif m == "ecall":
            self.word(0x00000073)
        elif m == "ebreak":
            self.word(0x00100073)
        else:
            raise ValueError(m)

    def li(self, rd, v):
        v &= MASK
        lo = sx(v, 12)
        hi = ((v - lo) >> 12) & 0xFFFFF
        if hi:
            self.op("lui", rd, hi)
            if lo:
                self.op("addi", rd, rd, lo)
        else:
            self.op("addi", rd, 0, lo)

    def la(self, rd, lab, add=0):
        """Absolute address of a label (below 2 KB * 2^20), always two words."""
        def hi(pc, L):
            v = L[lab] + add
            return ((((v - sx(v, 12)) >> 12) & 0xFFFFF) << 12) | (rd << 7) | 0x37

        def lo(pc, L):
            return enc_i(sx(L[lab] + add, 12), rd, 0, rd, 0x13)
        self.code += [hi, lo]

    def build(self):
        return [c if isinstance(c, int) else c(4 * i, self.labels) for i, c in enumerate(self.code)]


class Halt(Exception):
    def __init__(self, cause, value=0):
        self.cause, self.value = cause, value


BUS_ERR = 0x40000000     # addresses with this bit answer with an error on the test bus


class Model:
    def __init__(self, words, mem_words=16384):
        self.mem = [0] * mem_words
        self.mem[:len(words)] = words
        self.x = [0] * 32
        self.pc = 0
        self.trace = []          # (pc, rd, value)
        self.used = set()        # mnemonics executed

    def load(self, addr, size):
        if addr % size:
            raise Halt(4, addr)
        if addr & BUS_ERR:
            raise Halt(5, addr)
        w = self.mem[(addr >> 2) % len(self.mem)]
        return (w >> (8 * (addr & 3))) & ((1 << (8 * size)) - 1)

    def store(self, addr, size, val):
        if addr % size:
            raise Halt(6, addr)
        if addr & BUS_ERR:
            raise Halt(7, addr)
        i = (addr >> 2) % len(self.mem)
        sh = 8 * (addr & 3)
        m = ((1 << (8 * size)) - 1) << sh
        self.mem[i] = (self.mem[i] & ~m | (val << sh) & m) & MASK

    def alu(self, f3, alt, a, b):
        return [lambda: a - b if alt else a + b, lambda: a << (b & 31), lambda: int(s32(a) < s32(b)),
                lambda: int((a & MASK) < (b & MASK)), lambda: a ^ b,
                lambda: (s32(a) >> (b & 31)) if alt else (a >> (b & 31)), lambda: a | b, lambda: a & b][f3]() & MASK

    def step(self):
        pc = self.pc
        if pc & BUS_ERR:
            raise Halt(1, pc)
        ir = self.mem[(pc >> 2) % len(self.mem)]
        op, rd, f3 = ir & 0x7F, (ir >> 7) & 31, (ir >> 12) & 7
        r1, r2, f7 = (ir >> 15) & 31, (ir >> 20) & 31, ir >> 25
        a, b = self.x[r1], self.x[r2]
        imm = sx(ir >> 20, 12)
        nxt, res = (pc + 4) & MASK, None
        name = None
        find = lambda tab, key: next((k for k, v in tab.items() if v == key), None)
        if op in (0x37, 0x17):
            name = "lui" if op == 0x37 else "auipc"
            res = (ir & 0xFFFFF000) + (pc if op == 0x17 else 0)
        elif op == 0x6F:
            name = "jal"
            off = sx((((ir >> 31) & 1) << 20) | (((ir >> 12) & 0xFF) << 12) | (((ir >> 20) & 1) << 11) | (((ir >> 21) & 0x3FF) << 1), 21)
            res, nxt = pc + 4, (pc + off) & MASK
        elif op == 0x67 and f3 == 0:
            name = "jalr"
            res, nxt = pc + 4, (a + imm) & MASK & ~1
        elif op == 0x63:
            name = find(BRANCH, f3)
            if name:
                t = {"beq": a == b, "bne": a != b, "blt": s32(a) < s32(b), "bge": s32(a) >= s32(b),
                     "bltu": a < b, "bgeu": a >= b}[name]
                if t:
                    off = sx((((ir >> 31) & 1) << 12) | (((ir >> 7) & 1) << 11) | (((ir >> 25) & 0x3F) << 5) | (((ir >> 8) & 0xF) << 1), 13)
                    nxt = (pc + off) & MASK
        elif op == 0x03:
            name = find(LOADS, f3)
            if name:
                size = 1 << (f3 & 3)
                v = self.load((a + imm) & MASK, size)
                res = sx(v, 8 * size) if f3 < 4 else v
        elif op == 0x23:
            name = find(STORES, f3)
            if name:
                off = sx((f7 << 5) | rd, 12)
                self.store((a + off) & MASK, 1 << f3, b)
        elif op == 0x13:
            if f3 in (1, 5):
                name = find(SHIFTS, (f3, f7))
                if name:
                    res = self.alu(f3, f7 == 0x20, a, r2)
            else:
                name = find(I_OPS, f3)
                res = self.alu(f3, False, a, imm & MASK)
        elif op == 0x33:
            name = find(R_OPS, (f3, f7))
            if name:
                res = self.alu(f3, f7 == 0x20, a, b)
        elif op == 0x0F and f3 == 0:
            name = "fence"
        elif ir == 0x73:
            self.used.add("ecall"); raise Halt(11)
        elif ir == 0x100073:
            self.used.add("ebreak"); raise Halt(3)
        if name is None:
            raise Halt(2, ir)
        self.used.add(name)
        if nxt & 2:
            raise Halt(0, nxt)
        wrote = 0
        if res is not None and op not in (0x63, 0x23) and rd:
            self.x[rd] = res & MASK
            wrote = rd
        self.trace.append((pc, wrote, self.x[wrote] if wrote else 0))
        self.pc = nxt

    def run(self, limit=200000):
        try:
            for _ in range(limit):
                self.step()
        except Halt as h:
            self.halt_value = h.value
            return h.cause
        raise RuntimeError("program did not stop")
