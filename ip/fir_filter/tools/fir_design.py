#!/usr/bin/env python3
"""Design coefficients for the Gateware Labs fir_filter core. Standard library only.

  python fir_design.py lowpass  --fs 100e6 --cutoff 5e6 --transition 2e6 --atten 60
  python fir_design.py highpass --fs 48000 --cutoff 1000 --transition 500
  python fir_design.py bandpass --fs 100e6 --cutoff 10e6 20e6 --transition 3e6 --check

Writes fir_coeffs.vh (parameters and an instance to paste) and fir_response.svg.
--check simulates the RTL with Icarus Verilog and compares every output sample with Python.
"""
import argparse, cmath, math, os, random, shutil, subprocess, sys, tempfile

RTL = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "rtl", "fir_filter.v")


def bessel_i0(x):
    s = t = 1.0
    for k in range(1, 40):
        t *= (x / (2 * k)) ** 2
        s += t
    return s


def design(kind, fs, cut, trans, atten, taps=None):
    """Kaiser-windowed sinc. The cut-off is the middle of the transition band."""
    if atten > 50:
        beta = 0.1102 * (atten - 8.7)
    elif atten >= 21:
        beta = 0.5842 * (atten - 21) ** 0.4 + 0.07886 * (atten - 21)
    else:
        beta = 0.0
    if taps is None:
        taps = int(math.ceil((atten - 7.95) / (2.285 * 2 * math.pi * trans / fs))) + 1
        taps = max(taps, 3)
        if taps % 2 == 0:
            taps += 1                                    # odd length: works for every filter type
    if taps % 2 == 0 and kind == "highpass":
        raise ValueError("a high-pass filter needs an odd number of taps")
    m = (taps - 1) / 2.0

    def lp(fc, n):
        k = n - m
        return 2 * fc / fs if k == 0 else math.sin(2 * math.pi * fc / fs * k) / (math.pi * k)

    h = []
    for n in range(taps):
        w = bessel_i0(beta * math.sqrt(max(0.0, 1 - ((n - m) / m) ** 2))) / bessel_i0(beta)
        if kind == "lowpass":
            v = lp(cut[0], n)
        elif kind == "highpass":
            v = (1.0 if n == m else 0.0) - lp(cut[0], n)
        else:
            v = lp(cut[1], n) - lp(cut[0], n)
        h.append(v * w)
    return h


def quantise(h, cw):
    """Largest power-of-two scale at which every coefficient still fits in cw signed bits."""
    top = (1 << (cw - 1)) - 1
    peak = max(abs(v) for v in h)
    shift = int(math.floor(math.log2(top / peak)))
    while max(abs(round(v * 2 ** shift)) for v in h) > top:
        shift -= 1
    return [int(round(v * 2 ** shift)) for v in h], shift


def gain_db(h, f, fs):
    z = cmath.exp(-2j * math.pi * f / fs)
    acc = 0j
    for c in reversed(h):
        acc = acc * z + c
    return 20 * math.log10(max(abs(acc), 1e-12))


def measure(kind, h, fs, cut, trans, points=2000):
    """Worst pass-band deviation (dB) and least stop-band attenuation (dB), from the real response."""
    half = trans / 2
    ripple, atten = 0.0, 999.0
    for i in range(points + 1):
        f = fs / 2 * i / points
        if kind == "lowpass":
            pas, stop = f <= cut[0] - half, f >= cut[0] + half
        elif kind == "highpass":
            pas, stop = f >= cut[0] + half, f <= cut[0] - half
        else:
            pas = cut[0] + half <= f <= cut[1] - half
            stop = f <= cut[0] - half or f >= cut[1] + half
        if pas:
            ripple = max(ripple, abs(gain_db(h, f, fs)))
        if stop:
            atten = min(atten, -gain_db(h, f, fs))
    return ripple, atten


def plot(path, fs, ideal, fixed, atten):
    w, ht, lo = 760, 340, -max(100.0, atten + 40)
    px = lambda f: 60 + f / (fs / 2) * (w - 80)
    py = lambda db: 20 + (5 - max(db, lo)) / (5 - lo) * (ht - 70)
    unit, div = ("MHz", 1e6) if fs >= 2e6 else ("kHz", 1e3) if fs >= 2e3 else ("Hz", 1.0)
    s = ['<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 %d %d" font-family="sans-serif" font-size="12">' % (w, ht),
         '<rect width="100%" height="100%" fill="#fff"/>']
    for db in range(0, int(lo) - 1, -20):
        s.append('<line x1="60" x2="%d" y1="%.1f" y2="%.1f" stroke="#ddd"/><text x="52" y="%.1f" text-anchor="end" fill="#333">%d</text>'
                 % (w - 20, py(db), py(db), py(db) + 4, db))
    for i in range(6):
        f = fs / 2 * i / 5
        s.append('<text x="%.1f" y="%d" text-anchor="middle" fill="#333">%g</text>' % (px(f), ht - 32, f / div))
    for coeffs, colour, dash in ((ideal, "#999", ' stroke-dasharray="4 3"'), (fixed, "#0b6bcb", "")):
        pts = " ".join("%.1f,%.1f" % (px(f), py(gain_db(coeffs, f, fs))) for f in (fs / 2 * i / 700 for i in range(701)))
        s.append('<polyline points="%s" fill="none" stroke="%s" stroke-width="1.5"%s/>' % (pts, colour, dash))
    s.append('<text x="%d" y="%d" text-anchor="middle" fill="#333">frequency (%s)  -  gain in dB  -  blue: fixed point, grey: floating point</text></svg>'
             % (w / 2, ht - 10, unit))
    with open(path, "w", encoding="utf-8") as fh:
        fh.write("".join(s))


def verilog(q, shift, w, cw, out_w):
    words = ["%d'h%0*x" % (cw, (cw + 3) // 4, c & ((1 << cw) - 1)) for c in reversed(q)]   # tap 0 is the lowest word
    rows = ",\n        ".join(", ".join(words[i:i + 6]) for i in range(0, len(words), 6))
    return ("// generated by fir_design.py\n"
            "localparam integer FIR_N = %d, FIR_CW = %d, FIR_SHIFT = %d;\n"
            "localparam [FIR_N*FIR_CW-1:0] FIR_COEFFS = {\n        %s};\n\n"
            "// fir_filter #(.N(FIR_N), .W(%d), .CW(FIR_CW), .OUT_W(%d), .SHIFT(FIR_SHIFT), .COEFFS(FIR_COEFFS)) u_fir (\n"
            "//     .clk(clk), .rst(rst), .in_valid(in_valid), .in_data(in_data), .out_valid(out_valid), .out_data(out_data));\n"
            % (len(q), cw, shift, rows, w, out_w))


def check(q, shift, w, cw, out_w, samples=2000):
    """Run the RTL on random and full-scale data; compare with the same arithmetic in Python."""
    iverilog = shutil.which("iverilog") or r"C:\iverilog\bin\iverilog.exe"
    vvp = shutil.which("vvp") or r"C:\iverilog\bin\vvp.exe"
    if not os.path.exists(iverilog):
        sys.exit("--check needs Icarus Verilog (iverilog) on the PATH")
    rnd = random.Random(1)
    top = (1 << (w - 1)) - 1
    x = [rnd.randint(-top - 1, top) for _ in range(samples)]
    x += [top if c >= 0 else -top - 1 for c in reversed(q)]          # the worst case for overflow
    hi = (1 << (out_w - 1)) - 1
    expect = []
    for n in range(len(x)):
        acc = sum(c * x[n - i] for i, c in enumerate(q) if n >= i)
        acc = (acc + (1 << (shift - 1) if shift else 0)) >> shift
        expect.append(min(hi, max(-hi - 1, acc)))
    with tempfile.TemporaryDirectory() as d:
        with open(os.path.join(d, "x.hex"), "w") as fh:
            fh.write("\n".join("%x" % (v & ((1 << w) - 1)) for v in x))
        with open(os.path.join(d, "tb.v"), "w") as fh:
            fh.write("""`timescale 1ns/1ps
module tb;
%s    reg clk = 0, rst = 1, iv = 0;
    reg signed [%d:0] din = 0;
    reg [%d:0] mem [0:%d];
    wire ov; wire signed [%d:0] dout;
    integer i;
    always #5 clk = ~clk;
    fir_filter #(.N(FIR_N), .W(%d), .CW(FIR_CW), .OUT_W(%d), .SHIFT(FIR_SHIFT), .COEFFS(FIR_COEFFS)) u (
        .clk(clk), .rst(rst), .in_valid(iv), .in_data(din), .out_valid(ov), .out_data(dout));
    always @(negedge clk) if (ov) $display("Y %%0d", dout);
    initial begin
        $readmemh("x.hex", mem);
        repeat (3) @(negedge clk);
        rst = 0;
        for (i = 0; i < %d; i = i + 1) begin iv = 1; din = mem[i]; @(negedge clk); end
        iv = 0;
        repeat (3) @(negedge clk);
        $finish;
    end
endmodule
""" % (verilog(q, shift, w, cw, out_w), w - 1, w - 1, len(x) - 1, out_w - 1, w, out_w, len(x)))
        subprocess.run([iverilog, "-g2012", "-o", "s.vvp", os.path.abspath(RTL), "tb.v"], cwd=d, check=True)
        out = subprocess.run([vvp, "s.vvp"], cwd=d, check=True, capture_output=True, text=True).stdout
    got = [int(line.split()[1]) for line in out.splitlines() if line.startswith("Y ")]
    bad = sum(a != b for a, b in zip(got, expect)) + abs(len(got) - len(expect))
    return bad, len(expect)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("type", choices=["lowpass", "highpass", "bandpass"])
    ap.add_argument("--fs", type=float, required=True, help="sample rate, Hz")
    ap.add_argument("--cutoff", type=float, nargs="+", required=True, help="one frequency, or two for bandpass")
    ap.add_argument("--transition", type=float, required=True, help="transition band width, Hz")
    ap.add_argument("--atten", type=float, default=60.0, help="stop-band attenuation wanted, dB")
    ap.add_argument("--taps", type=int, help="force the number of taps")
    ap.add_argument("--width", type=int, default=16, help="input width W")
    ap.add_argument("--coeff-width", type=int, default=16, help="coefficient width CW")
    ap.add_argument("--out-width", type=int, default=16, help="output width OUT_W")
    ap.add_argument("--out", default=".", help="output folder")
    ap.add_argument("--check", action="store_true", help="simulate the RTL and compare")
    a = ap.parse_args()
    if len(a.cutoff) != (2 if a.type == "bandpass" else 1):
        ap.error("%s needs %d cut-off value(s)" % (a.type, 2 if a.type == "bandpass" else 1))
    if not all(a.transition / 2 < f < a.fs / 2 - a.transition / 2 for f in a.cutoff) or a.cutoff != sorted(a.cutoff):
        ap.error("cut-offs must be ascending and leave room for the transition band inside 0 .. fs/2")
    try:
        h = design(a.type, a.fs, a.cutoff, a.transition, a.atten, a.taps)
    except ValueError as e:
        ap.error(str(e))
    q, shift = quantise(h, a.coeff_width)
    if shift < 0:
        ap.error("coefficient width too small for this filter")
    fixed = [c / 2 ** shift for c in q]
    ripple, atten = measure(a.type, fixed, a.fs, a.cutoff, a.transition)
    os.makedirs(a.out, exist_ok=True)
    with open(os.path.join(a.out, "fir_coeffs.vh"), "w") as fh:
        fh.write(verilog(q, shift, a.width, a.coeff_width, a.out_width))
    plot(os.path.join(a.out, "fir_response.svg"), a.fs, h, fixed, a.atten)
    print("taps %d, SHIFT %d, zero coefficients %d" % (len(q), shift, q.count(0)))
    print("measured after rounding: pass band within %.3f dB, stop band %.1f dB down (asked for %g)" % (ripple, atten, a.atten))
    if atten < a.atten - 1:
        print("WARNING: the request is not met. Try a larger --coeff-width or --taps.")
    print("wrote fir_coeffs.vh and fir_response.svg in %s" % os.path.abspath(a.out))
    if a.check:
        bad, n = check(q, shift, a.width, a.coeff_width, a.out_width)
        print("RTL check: %s (%d samples, %d differ)" % ("PASSED" if bad == 0 else "FAILED", n, bad))
        sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
