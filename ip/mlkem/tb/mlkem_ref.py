#!/usr/bin/env python3
"""Reference model of ML-KEM (FIPS 203), written from the standard. Standard library only.

usage:  python mlkem_ref.py selftest           round trips + exhaustive check of the RTL arithmetic
        python mlkem_ref.py openssl [exe]    compare with OpenSSL 3.5 or newer
        python mlkem_ref.py acvp <dir>         check against NIST ACVP JSON files found in <dir>

It is a model for testing the RTL, not a secure implementation (Python is not constant time).
"""
import hashlib, json, os, pathlib, subprocess, sys, tempfile

Q = 3329
N = 256
PARAMS = {2: dict(eta1=3, eta2=2, du=10, dv=4),     # ML-KEM-512
          3: dict(eta1=2, eta2=2, du=10, dv=4),     # ML-KEM-768
          4: dict(eta1=2, eta2=2, du=11, dv=5)}     # ML-KEM-1024


def brv7(i):
    return int(format(i, "07b")[::-1], 2)


ZETA = [pow(17, brv7(i), Q) for i in range(128)]
GAMMA = [pow(17, 2 * brv7(i) + 1, Q) for i in range(128)]


def H(b):
    return hashlib.sha3_256(b).digest()


def G(b):
    d = hashlib.sha3_512(b).digest()
    return d[:32], d[32:]


def J(b):
    return hashlib.shake_256(b).digest(32)


def PRF(eta, s, n):
    return hashlib.shake_256(s + bytes([n])).digest(64 * eta)


def sample_ntt(seed):
    """Algorithm 7. seed is 34 bytes."""
    size = 840
    while True:
        buf = hashlib.shake_128(seed).digest(size)
        a = []
        for p in range(0, size, 3):
            d1 = buf[p] | (buf[p + 1] & 15) << 8
            d2 = buf[p + 1] >> 4 | buf[p + 2] << 4
            for d in (d1, d2):
                if d < Q and len(a) < N:
                    a.append(d)
            if len(a) == N:
                return a
        size *= 2


def cbd(eta, b):
    """Algorithm 8."""
    v = int.from_bytes(b, "little")
    out = []
    for i in range(N):
        w = v >> (2 * eta * i)
        x = bin(w & ((1 << eta) - 1)).count("1")
        y = bin((w >> eta) & ((1 << eta) - 1)).count("1")
        out.append((x - y) % Q)
    return out


def ntt(f):
    f, i, length = f[:], 1, 128
    while length >= 2:
        for start in range(0, N, 2 * length):
            z = ZETA[i]
            i += 1
            for j in range(start, start + length):
                t = z * f[j + length] % Q
                f[j + length] = (f[j] - t) % Q
                f[j] = (f[j] + t) % Q
        length //= 2
    return f


def intt(f):
    f, i, length = f[:], 127, 2
    while length <= 128:
        for start in range(0, N, 2 * length):
            z = ZETA[i]
            i -= 1
            for j in range(start, start + length):
                t = f[j]
                f[j] = (t + f[j + length]) % Q
                f[j + length] = z * (f[j + length] - t) % Q
        length *= 2
    return [x * 3303 % Q for x in f]


def mul(a, b):
    """Algorithms 11 and 12."""
    c = [0] * N
    for i in range(128):
        a0, a1, b0, b1 = a[2 * i], a[2 * i + 1], b[2 * i], b[2 * i + 1]
        c[2 * i] = (a0 * b0 + a1 * b1 * GAMMA[i]) % Q
        c[2 * i + 1] = (a0 * b1 + a1 * b0) % Q
    return c


def add(a, b):
    return [(x + y) % Q for x, y in zip(a, b)]


def sub(a, b):
    return [(x - y) % Q for x, y in zip(a, b)]


def byte_encode(f, d):
    v = 0
    for i, x in enumerate(f):
        v |= x << (d * i)
    return v.to_bytes(32 * d, "little")


def byte_decode(b, d):
    v = int.from_bytes(b, "little")
    f = [(v >> (d * i)) & ((1 << d) - 1) for i in range(N)]
    return [x % Q for x in f] if d == 12 else f


def compress(f, d):
    return [((x << d) + 1664) // Q % (1 << d) for x in f]


def decompress(f, d):
    return [(Q * y + (1 << (d - 1))) >> d for y in f]


def matrix(rho, k):
    return [[sample_ntt(rho + bytes([j, i])) for j in range(k)] for i in range(k)]


def pke_keygen(d, k):
    p = PARAMS[k]
    rho, sigma = G(d + bytes([k]))
    a = matrix(rho, k)
    s = [ntt(cbd(p["eta1"], PRF(p["eta1"], sigma, i))) for i in range(k)]
    e = [ntt(cbd(p["eta1"], PRF(p["eta1"], sigma, k + i))) for i in range(k)]
    t = []
    for i in range(k):
        acc = e[i]
        for j in range(k):
            acc = add(acc, mul(a[i][j], s[j]))
        t.append(acc)
    ek = b"".join(byte_encode(x, 12) for x in t) + rho
    dk = b"".join(byte_encode(x, 12) for x in s)
    return ek, dk


def pke_encrypt(ek, m, r, k):
    p = PARAMS[k]
    t = [byte_decode(ek[384 * i:384 * i + 384], 12) for i in range(k)]
    a = matrix(ek[384 * k:], k)
    y = [ntt(cbd(p["eta1"], PRF(p["eta1"], r, i))) for i in range(k)]
    e1 = [cbd(p["eta2"], PRF(p["eta2"], r, k + i)) for i in range(k)]
    e2 = cbd(p["eta2"], PRF(p["eta2"], r, 2 * k))
    c1 = b""
    for i in range(k):
        acc = [0] * N
        for j in range(k):
            acc = add(acc, mul(a[j][i], y[j]))
        u = add(intt(acc), e1[i])
        c1 += byte_encode(compress(u, p["du"]), p["du"])
    acc = [0] * N
    for j in range(k):
        acc = add(acc, mul(t[j], y[j]))
    v = add(add(intt(acc), e2), decompress(byte_decode(m, 1), 1))
    return c1 + byte_encode(compress(v, p["dv"]), p["dv"])


def pke_decrypt(dk, c, k):
    p = PARAMS[k]
    du, dv = p["du"], p["dv"]
    u = [decompress(byte_decode(c[32 * du * i:32 * du * (i + 1)], du), du) for i in range(k)]
    v = decompress(byte_decode(c[32 * du * k:], dv), dv)
    s = [byte_decode(dk[384 * i:384 * i + 384], 12) for i in range(k)]
    acc = [0] * N
    for i in range(k):
        acc = add(acc, mul(s[i], ntt(u[i])))
    return byte_encode(compress(sub(v, intt(acc)), 1), 1)


def keygen(d, z, k):
    ek, dk = pke_keygen(d, k)
    return ek, dk + ek + H(ek) + z


def check_ek(ek, k):
    """FIPS 203 section 7.2: length and modulus check."""
    return len(ek) == 384 * k + 32 and all(
        byte_encode(byte_decode(ek[384 * i:384 * i + 384], 12), 12) == ek[384 * i:384 * i + 384] for i in range(k))


def check_dk(dk, k):
    """FIPS 203 section 7.3: length and hash check."""
    return len(dk) == 768 * k + 96 and H(dk[384 * k:768 * k + 32]) == dk[768 * k + 32:768 * k + 64]


def encaps(ek, m, k):
    ss, r = G(m + H(ek))
    return ss, pke_encrypt(ek, m, r, k)


def decaps(dk, c, k):
    dkp, ek = dk[:384 * k], dk[384 * k:768 * k + 32]
    h, z = dk[768 * k + 32:768 * k + 64], dk[768 * k + 64:]
    m = pke_decrypt(dkp, c, k)
    ss, r = G(m + h)
    rej = J(z + c)
    return ss if pke_encrypt(ek, m, r, k) == c else rej


# ------------------------------------------------------------------------------------------------
def check_arithmetic():
    """Exhaustive check of the reduction used by rtl/mlkem_modmul.v over its whole input range."""
    for x in range(Q * Q):
        t = (x * 5039) >> 24
        r = x - t * Q
        if not 0 <= r < 2 * Q:
            return False
    return True


def selftest():
    for k in (2, 3, 4):
        for n in range(3):
            d, z, m = os.urandom(32), os.urandom(32), os.urandom(32)
            ek, dk = keygen(d, z, k)
            ss, c = encaps(ek, m, k)
            assert check_ek(ek, k) and check_dk(dk, k)
            assert decaps(dk, c, k) == ss
            bad = bytes([c[0] ^ 1]) + c[1:]
            assert decaps(dk, bad, k) == J(z + bad)
        print("k=%d round trips ok" % k)
    assert check_arithmetic()
    print("reduction exhaustive check ok (0 <= x < q*q)")


def openssl_check(exe="openssl", runs=10):
    """Cross-check against OpenSSL 3.5 or newer: same seeds must give the same keys, ciphertext and secret."""
    bad = 0
    with tempfile.TemporaryDirectory() as tmp:
        t = pathlib.Path(tmp)

        def run(*a):
            subprocess.run([exe, *a], check=True, capture_output=True, cwd=tmp)

        for k, name in ((2, "ML-KEM-512"), (3, "ML-KEM-768"), (4, "ML-KEM-1024")):
            for n in range(runs):
                d, z, m = os.urandom(32), os.urandom(32), os.urandom(32)
                ek, dk = keygen(d, z, k)
                ss, c = encaps(ek, m, k)
                run("genpkey", "-algorithm", name, "-pkeyopt", "hexseed:" + (d + z).hex(),
                    "-outform", "DER", "-out", "key.der")
                run("pkey", "-inform", "DER", "-in", "key.der", "-pubout", "-outform", "DER", "-out", "pub.der")
                bad += (t / "pub.der").read_bytes()[-len(ek):] != ek
                bad += dk not in (t / "key.der").read_bytes()
                run("pkeyutl", "-encap", "-pubin", "-keyform", "DER", "-inkey", "pub.der",
                    "-pkeyopt", "hexikme:" + m.hex(), "-out", "c.bin", "-secret", "ss.bin")
                bad += (t / "c.bin").read_bytes() != c or (t / "ss.bin").read_bytes() != ss
                cbad = bytes([c[0] ^ 1]) + c[1:]
                (t / "bad.bin").write_bytes(cbad)
                run("pkeyutl", "-decap", "-keyform", "DER", "-inkey", "key.der", "-in", "bad.bin",
                    "-secret", "rej.bin")
                bad += (t / "rej.bin").read_bytes() != decaps(dk, cbad, k)
            print("%s: %d random seeds compared with OpenSSL" % (name, runs))
    print("mismatches:", bad)
    return bad == 0


def acvp(folder):
    """Runs every ML-KEM test case in the NIST ACVP-Server JSON files (internalProjection.json)."""
    sets = {"ML-KEM-512": 2, "ML-KEM-768": 3, "ML-KEM-1024": 4}
    count, fails = {}, 0
    b = bytes.fromhex
    for path in sorted(pathlib.Path(folder).rglob("*.json")):
        data = json.loads(path.read_text())
        for grp in data.get("testGroups", []):
            k = sets.get(grp.get("parameterSet"))
            if not k:
                continue
            fn = grp.get("function", "keyGen")
            for t in grp["tests"]:
                if fn == "keyGen":
                    ek, dk = keygen(b(t["d"]), b(t["z"]), k)
                    ok = ek == b(t["ek"]) and dk == b(t["dk"])
                elif fn == "encapsulation":
                    ss, c = encaps(b(t["ek"]), b(t["m"]), k)
                    ok = ss == b(t["k"]) and c == b(t["c"])
                elif fn == "decapsulation":
                    ok = decaps(b(t.get("dk") or grp["dk"]), b(t["c"]), k) == b(t["k"])
                elif fn == "encapsulationKeyCheck":
                    ok = check_ek(b(t["ek"]), k) == t["testPassed"]
                elif fn == "decapsulationKeyCheck":
                    ok = check_dk(b(t["dk"]), k) == t["testPassed"]
                else:
                    continue
                count[fn] = count.get(fn, 0) + 1
                fails += not ok
    print("cases:", count, "failures:", fails)
    return bool(count) and not fails


if __name__ == "__main__":
    if sys.argv[1:2] == ["acvp"]:
        sys.exit(0 if acvp(sys.argv[2]) else 1)
    if sys.argv[1:2] == ["openssl"]:
        sys.exit(0 if openssl_check(*sys.argv[2:3]) else 1)
    selftest()
