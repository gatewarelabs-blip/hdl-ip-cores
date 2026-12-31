#!/usr/bin/env python3
"""Reference model and test-vector generator for the fpu core.

The model uses exact rational arithmetic (fractions.Fraction): every operation is
computed exactly and then rounded once. It shares no structure with the RTL.
FP32 results are also cross-checked against the host's IEEE-754 double arithmetic.

usage: python fpu_ref.py [--seed S] [--scale K] [--out FILE]
"""
import argparse, math, pathlib, random, struct
from fractions import Fraction as F

#        exp  man  bias  emin
FMT = {0: (8, 23, 127, -126),   # FP32
       1: (8, 7, 127, -126)}    # BF16


def width(f):
    return 1 + FMT[f][0] + FMT[f][1]


def decode(f, x):
    """-> (kind, sign, magnitude, signalling)"""
    ew, mw, bias, emin = FMT[f]
    s = x >> (ew + mw) & 1
    e = x >> mw & ((1 << ew) - 1)
    m = x & ((1 << mw) - 1)
    if e == (1 << ew) - 1:
        if m == 0:
            return "inf", s, F(0), False
        return "nan", s, F(0), not (m >> (mw - 1))
    if e == 0:
        return "num", s, F(m, 1 << mw) * F(2) ** emin, False
    return "num", s, (1 + F(m, 1 << mw)) * F(2) ** (e - bias), False


def qnan(f):
    return {0: 0x7FC00000, 1: 0x7FC0}[f]


def maxfin(f):
    return {0: 0x7F7FFFFF, 1: 0x7F7F}[f]


def infinity(f, s):
    return {0: 0x7F800000, 1: 0x7F80}[f] | s << (width(f) - 1)


def floor_log2(x):
    e = x.numerator.bit_length() - x.denominator.bit_length()
    return e if x >= F(2) ** e else e - 1


def rnd(f, s, mag):
    """Round the non-zero exact value (-1)^s * mag to nearest even -> (bits, flags NV OF UF NX)."""
    ew, mw, bias, emin = FMT[f]
    e = floor_log2(mag)
    tiny = e < emin
    q = max(e, emin) - mw                       # weight of the last kept bit
    scaled = mag / F(2) ** q
    n = scaled.numerator // scaled.denominator
    rem = scaled - n
    inexact = rem != 0
    half = F(1, 2)
    up = rem > half or (rem == half and n & 1)
    n += up
    val = n * F(2) ** q
    maxval = decode(f, maxfin(f))[2]
    sb = s << (ew + mw)
    if val > maxval:
        return infinity(f, s), 0b0101
    if val == 0:
        bits = 0
    else:
        e2 = floor_log2(val)
        if e2 < emin:
            bits = int(val / F(2) ** (emin - mw))
        else:
            bits = ((e2 + bias) << mw) | (int(val / F(2) ** (e2 - mw)) - (1 << mw))
    return bits | sb, (0b0010 if tiny and inexact else 0) | (0b0001 if inexact else 0)


def scalar(op, f, a, b):
    ka, sa, ma, na = decode(f, a)
    kb, sb, mb, nb = decode(f, b)
    nv = 8 if (na or nb) else 0
    if op == 1:
        sb ^= 1
    if ka == "nan" or kb == "nan":
        return qnan(f), nv
    if op == 2:
        s = sa ^ sb
        if (ka == "inf" and kb == "num" and mb == 0) or (kb == "inf" and ka == "num" and ma == 0):
            return qnan(f), 8
        if ka == "inf" or kb == "inf":
            return infinity(f, s), 0
        v = ma * mb
        if v == 0:
            return s << (width(f) - 1), 0
        return rnd(f, s, v)
    if ka == "inf" and kb == "inf" and sa != sb:
        return qnan(f), 8
    if ka == "inf":
        return infinity(f, sa), 0
    if kb == "inf":
        return infinity(f, sb), 0
    v = (-ma if sa else ma) + (-mb if sb else mb)
    if v == 0:
        return (sa if sa == sb else 0) << (width(f) - 1), 0
    return rnd(f, int(v < 0), abs(v))


# ------------------------------------------------------------------ host cross-check
def host_check(rng, n=20000):
    f32 = lambda x: struct.unpack("<f", struct.pack("<I", x))[0]
    done = 0
    while done < n:
        a, b = rand_elem(rng, 0), rand_elem(rng, 0)
        x, y = f32(a), f32(b)
        if math.isnan(x) or math.isnan(y) or math.isinf(x) or math.isinf(y):
            continue
        for op, r in ((0, x + y), (1, x - y), (2, x * y)):
            try:
                want = struct.unpack("<I", struct.pack("<f", r))[0]
            except OverflowError:
                want = 0x7F800000 | (0x80000000 if r < 0 else 0)
            got = scalar(op, 0, a, b)[0]
            assert got == want, ("model differs from host", op, hex(a), hex(b), hex(got), hex(want))
        done += 1


# ------------------------------------------------------------------ stimulus
def corners(f):
    ew, mw = FMT[f][0], FMT[f][1]
    sb = 1 << (ew + mw)
    one = FMT[f][2] << mw
    top = ((1 << ew) - 1) << mw
    base = [0, 1, (1 << mw) - 1, 1 << mw, one - 1, one, one + 1, maxfin(f), qnan(f), top, top | 1]
    base = [x for x in base if x < sb]
    return [x | s for x in base for s in (0, sb)]


def rand_elem(rng, f):
    ew, mw, bias = FMT[f][0], FMT[f][1], FMT[f][2]
    r = rng.random()
    s = rng.getrandbits(1) << (ew + mw)
    emax = (1 << ew) - 1
    if r < 0.45:
        return rng.getrandbits(1 + ew + mw)
    if r < 0.65:                                     # near 1.0
        return s | (max(1, min(emax - 1, bias + rng.randint(-3, 3))) << mw) | rng.getrandbits(mw)
    if r < 0.75:                                     # subnormal / tiny
        return s | (rng.randint(0, 2) << mw) | rng.getrandbits(mw)
    if r < 0.83:                                     # huge
        return s | ((emax - rng.randint(1, 2)) << mw) | rng.getrandbits(mw)
    if r < 0.90:                                     # few significant bits: ties and exact cases
        return s | (rng.randint(1, emax - 1) << mw) | (rng.choice((0, 1, (1 << mw) - 1, 1 << (mw - 1))))
    return rng.choice(corners(f))


def build(seed, scale):
    rng = random.Random(seed)
    host_check(rng)
    out = []
    for f in (0, 1):
        v = []
        c = corners(f)
        pairs = [(a, b) for a in c for b in c]                # every corner pair
        for a, b in pairs:
            v.append((rng.randrange(3), a, b))
        rng.shuffle(pairs)
        for a, b in pairs[:int(150 * scale)]:
            v += [(op, a, b) for op in (0, 1, 2)]
        for _ in range(int(2500 * scale)):
            a, b = rand_elem(rng, f), rand_elem(rng, f)
            if rng.random() < 0.25:                           # near-cancelling operands
                b = (a ^ (rng.getrandbits(1) << (width(f) - 1))) ^ rng.getrandbits(2)
            v.append((rng.randrange(3), a, b))
        rng.shuffle(v)
        out.append([(op, a, b) + scalar(op, f, a, b) for op, a, b in v])
    return out


def write(sets, path):
    text = ["// Generated by fpu_ref.py - do not edit.\nmodule fpu_vec;",
            "    localparam integer N = %d;\n    reg [101:0] m0 [0:N-1];\n    reg [101:0] m1 [0:N-1];\n    initial begin" % len(sets[0])]
    for f, v in enumerate(sets):
        assert len(v) == len(sets[0])
        for i, (op, a, b, y, fl) in enumerate(v):
            word = 0
            for val, bits in ((op, 2), (fl, 4), (y, 32), (b, 32), (a, 32)):
                word = word << bits | val
            text.append("        m%d[%d] = 102'h%x;" % (f, i, word))
    text.append("    end\nendmodule\n")
    pathlib.Path(path).write_text("\n".join(text))
    print("%s: %d vectors per format" % (path, len(sets[0])))


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--scale", type=float, default=1.0)
    ap.add_argument("--out", default=str(pathlib.Path(__file__).with_name("fpu_vec.v")))
    a = ap.parse_args()
    write(build(a.seed, a.scale), a.out)
