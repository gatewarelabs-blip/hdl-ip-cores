#!/usr/bin/env python3
"""Render a waveform figure (SVG) of each IP's own testbench.

usage: python scripts/gen_waves.py [ip ...]
For every ip/<name>/ it compiles the main testbench (first sim*.f) together with a small
dump module, simulates with Icarus Verilog, picks the busiest short window of the top-level
testbench signals and writes ip/<name>/docs/fig_waveform.svg. The picture therefore shows
real simulated signals, nothing drawn by hand.
"""
import pathlib, re, subprocess, sys, tempfile, html

ROOT = pathlib.Path(__file__).resolve().parent.parent
IP = ROOT / "ip"
MAX_SIG = 9
WIN_CLK = 36          # window length in clock periods
SKIP = re.compile(r"(^|_)(err|errs|seed|cnt|count|total|idx|i|j|k|tmp|r|rnd|pass|fail|exp|ref|model|log|sent|got|cyc|n)($|_|\d)", re.I)
BORING = re.compile(r"^(e|f|ok|d|c|t|n|m)\d*$|^e_|errs?\d*$|^fin|^done$|^start_all|^cycle|^time|^tick", re.I)
PREF = re.compile(r"valid|ready|en$|_en|start|done|busy|first|last|data|din|dout|in_|out_|req|ack|sel|addr|cmd|rsp|stb|we|sclk|mosi|miso|scl|sda|cs", re.I)


def parse_vcd(path, depth=1):
    ids, sigs, scope = {}, {}, []
    txt = pathlib.Path(path).read_text(errors="ignore").splitlines()
    i = 0
    while i < len(txt):
        l = txt[i].strip(); i += 1
        if l.startswith("$scope"):
            scope.append(l.split()[2])
        elif l.startswith("$upscope"):
            scope.pop()
        elif l.startswith("$var"):
            p = l.split()
            kind, w, code, name = p[1], int(p[2]), p[3], p[4]
            if 1 <= len(scope) <= depth and kind in ("reg", "wire") and not any(x["name"] == name for x in sigs.values()):
                sigs[code] = dict(name=name, w=w, ev=[])
        elif l.startswith("$enddefinitions"):
            break
    t = 0
    for l in txt[i:]:
        l = l.strip()
        if not l or l[0] == "$":
            continue
        if l[0] == "#":
            t = int(l[1:]); continue
        if l[0] in "01xzXZ" and len(l) > 1 and l[1:] in sigs:
            sigs[l[1:]]["ev"].append((t, l[0].lower()))
        elif l[0] == "b":
            v, c = l[1:].split()
            if c in sigs:
                sigs[c]["ev"].append((t, v.lower()))
    return list(sigs.values())


def value_at(s, t):
    v = None
    for tt, x in s["ev"]:
        if tt <= t: v = x
        else: break
    return v


def render(sigs, t0, t1, title, out):
    W, LM, RM, RH, TOP = 920, 190, 20, 30, 34
    n = len(sigs)
    H = TOP + n * RH + 30
    sx = lambda t: LM + (t - t0) * (W - LM - RM) / (t1 - t0)
    o = ['<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 %d %d" width="%d" height="%d" font-family="Consolas,Menlo,monospace" font-size="12">' % (W, H, W, H),
         '<rect width="100%" height="100%" fill="#0b1220"/>',
         '<text x="12" y="20" fill="#e6edf7" font-size="13" font-weight="bold">%s</text>' % html.escape(title)]
    # time grid
    span = t1 - t0
    step = 10 ** (len(str(int(span))) - 1)
    if span / step < 4: step //= 2
    g = (t0 // step + 1) * step
    while g < t1:
        x = sx(g)
        o.append('<line x1="%.1f" y1="%d" x2="%.1f" y2="%d" stroke="#1d2a44" stroke-width="1"/>' % (x, TOP - 6, x, H - 22))
        o.append('<text x="%.1f" y="%d" fill="#6f84a8" text-anchor="middle" font-size="10">%d ns</text>' % (x, H - 8, g / 1000.0))
        g += step
    for r, s in enumerate(sigs):
        y0 = TOP + r * RH; ym = y0 + RH / 2
        o.append('<text x="%d" y="%.1f" fill="#9db4d8" text-anchor="end">%s%s</text>' % (LM - 8, ym + 4, html.escape(s["name"]), "" if s["w"] == 1 else "[%d]" % (s["w"] - 1)))
        ev = [(t, v) for t, v in s["ev"]]
        # initial value at t0
        cur = value_at(s, t0)
        pts = [(t0, cur)] + [(t, v) for t, v in ev if t0 < t <= t1]
        if s["w"] == 1:
            d = []
            hi, lo = y0 + 5, y0 + RH - 5
            def yy(v): return hi if v == "1" else lo if v == "0" else ym
            px = None
            for k, (t, v) in enumerate(pts):
                x = sx(t)
                if k == 0: d.append("M%.1f %.1f" % (x, yy(v)))
                else:
                    d.append("L%.1f %.1f L%.1f %.1f" % (x, yy(pts[k-1][1]), x, yy(v)))
            d.append("L%.1f %.1f" % (sx(t1), yy(pts[-1][1])))
            col = "#4ad6c0" if "clk" not in s["name"] else "#7a8bad"
            o.append('<path d="%s" fill="none" stroke="%s" stroke-width="1.6"/>' % (" ".join(d), col))
        else:
            for k, (t, v) in enumerate(pts):
                xa = sx(t); xb = sx(pts[k + 1][0]) if k + 1 < len(pts) else sx(t1)
                if xb - xa < 0.5: continue
                bad = v is None or "x" in v or "z" in v
                o.append('<path d="M%.1f %.1f l3 -%d h%.1f l3 %d l-3 %d h-%.1f z" fill="%s" stroke="%s" stroke-width="1"/>' %
                         (xa, ym, RH // 2 - 5, max(xb - xa - 6, 0), RH // 2 - 5, RH // 2 - 5, max(xb - xa - 6, 0),
                          "#3a1c1c" if bad else "#13294b", "#e0605a" if bad else "#5aa2ff"))
                if v is not None and xb - xa > 26:
                    txt = "x" if bad else ("%0*X" % ((s["w"] + 3) // 4, int(v, 2)))
                    if len(txt) * 7 < xb - xa - 8:
                        o.append('<text x="%.1f" y="%.1f" fill="#cfe2ff" text-anchor="middle" font-size="11">%s</text>' % ((xa + xb) / 2, ym + 4, txt))
    o.append("</svg>")
    pathlib.Path(out).write_text("\n".join(o), encoding="utf-8")


def run_dump(name, files, tb, depth):
    with tempfile.TemporaryDirectory() as tmp:
        tmp = pathlib.Path(tmp)
        dump = tmp / "gw_dump.v"
        vcd = (tmp / "w.vcd").as_posix()
        dump.write_text('`timescale 1ns/1ps\nmodule gw_dump; initial begin $dumpfile("%s"); $dumpvars(%d, %s); #40000 $dumpoff; end endmodule\n' % (vcd, depth, tb))
        exe = tmp / "s.vvp"
        c = subprocess.run(["iverilog", "-g2012", "-s", tb, "-s", "gw_dump", "-o", str(exe), *files, str(dump)], capture_output=True, text=True)
        if c.returncode:
            print(name, "compile failed", c.stderr[:200]); return None
        subprocess.run(["vvp", str(exe)], capture_output=True, text=True, timeout=600)
        return parse_vcd(vcd, depth)


def make(name):
    d = IP / name
    lists = sorted(d.glob("sim*.f"))
    if not lists: return None
    files = [str((d / l.strip()).resolve()) for l in lists[0].read_text().splitlines() if l.strip()]
    tb = pathlib.Path(files[-1]).stem
    sigs = run_dump(name, files, tb, 1)
    good = [x for x in (sigs or []) if x["ev"] and x["w"] <= 64 and not SKIP.search(x["name"]) and not BORING.search(x["name"]) and "clk" not in x["name"] and bool(PREF.search(x["name"]))]
    for depth in (2, 3):
        if len(good) >= 4:
            break
        sigs = run_dump(name, files, tb, depth)
        good = [x for x in (sigs or []) if x["ev"] and x["w"] <= 64 and not SKIP.search(x["name"]) and not BORING.search(x["name"]) and "clk" not in x["name"] and bool(PREF.search(x["name"]))]
    if not sigs:
        return None
    sigs = [s for s in sigs if s["ev"] and s["w"] <= 64]
    clk = next((s for s in sigs if s["name"] in ("clk", "clock", "aclk", "wr_clk", "clk_i")), None)
    if clk is None:
        clk = next((s for s in sigs if "clk" in s["name"]), None)
    if clk is None or len(clk["ev"]) < 4:
        print(name, "no clock"); return None
    half = clk["ev"][3][0] - clk["ev"][2][0]
    period = half * 2
    cand = [s for s in sigs if s is not clk and not SKIP.search(s["name"]) and not BORING.search(s["name"]) and len(s["ev"]) > 2]
    if not cand:
        print(name, "no signals"); return None
    # busiest window
    tmax = max(t for s in cand for t, _ in s["ev"])
    win = period * WIN_CLK
    best, bt = -1, 0
    t = period * 4
    while t + win < tmax:
        sc = sum(1 for s in cand if sum(1 for tt, _ in s["ev"] if t <= tt < t + win) >= 2)
        sc = sc * 1000 + sum(sum(1 for tt, _ in s["ev"] if t <= tt < t + win) for s in cand) % 1000
        if sc > best: best, bt = sc, t
        t += period * 4
    t0, t1 = bt, bt + win
    act = [s for s in cand if len(set(v for tt, v in s["ev"] if t0 <= tt <= t1)) > 1 or sum(1 for tt, _ in s["ev"] if t0 <= tt <= t1) >= 2]
    act.sort(key=lambda s: (0 if PREF.search(s["name"]) else 1, -s["w"] if s["w"] > 1 else 0))
    act = sorted(act[:MAX_SIG - 1], key=lambda s: (s["w"] > 1, s["name"]))
    print("   ", ", ".join(x["name"] for x in act))
    out = d / "docs" / "fig_waveform.svg"
    render([clk] + act, t0, t1, "%s: simulated waveform from the testbench (Icarus Verilog)" % name, out)
    return out


def main():
    names = sys.argv[1:] or sorted(p.name for p in IP.iterdir() if list(p.glob("sim*.f")))
    for n in names:
        r = make(n)
        print("%-16s %s" % (n, r.name if r else "-"), flush=True)


if __name__ == "__main__":
    main()
