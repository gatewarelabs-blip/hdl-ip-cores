#!/usr/bin/env python3
"""Turn the Vivado reports in build/reports/<ip>/ into figures and guide sections.

usage: python scripts/gen_perf.py [--mhz 300]
Writes, for every measured IP:
  ip/<name>/docs/fig_performance.svg   utilisation (% of the device) and Fmax vs the target clock
and one catalogue-wide docs/fmax_all.svg plus docs/PERFORMANCE.md, then refreshes the
"Performance" section of every user guide (between <!-- perf:begin --> and <!-- perf:end -->).
All numbers come from the reports; nothing is typed in by hand.
"""
import html, json, pathlib, re, sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
IP = ROOT / "ip"
REP = ROOT / "build" / "reports"
CAP = 800.0          # estimated Fmax is capped here: clock-tree / pulse-width limits dominate above it
PART = "xcau10p-ffvb676-2-e (Artix UltraScale+, speed grade -2)"


def num(pat, text):
    m = re.search(pat, text)
    return (float(m.group(1)), float(m.group(2))) if m else (0.0, 0.0)


def measure(name, mhz):
    d = REP / name
    try:
        u = (d / "utilization.rpt").read_text()
        t = (d / "timing.rpt").read_text()
    except OSError:
        return None
    r = {}
    for key, pat in (("lut", r"\|\s*CLB LUTs\*?\s*\|\s*(\d+)\s*\|[^|]*\|[^|]*\|\s*(\d+)"),
                     ("ff", r"\|\s*CLB Registers\s*\|\s*(\d+)\s*\|[^|]*\|[^|]*\|\s*(\d+)"),
                     ("bram", r"\|\s*Block RAM Tile\s*\|\s*([\d.]+)\s*\|[^|]*\|[^|]*\|\s*(\d+)"),
                     ("dsp", r"\|\s*DSPs\s*\|\s*(\d+)\s*\|[^|]*\|[^|]*\|\s*(\d+)")):
        r[key] = num(pat, u)
    m = re.search(r"WNS\(ns\).*?\n\s*-+.*?\n\s*(-?\d+\.\d+)", t, re.S)
    if not m or r["lut"][1] == 0:
        return None
    r["wns"] = float(m.group(1))
    r["fmax"] = 1000.0 / (1000.0 / mhz - r["wns"])
    r["mhz"] = mhz
    return r


def card(name, r):
    W, H = 760, 250
    o = ['<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 %d %d" width="%d" height="%d" font-family="Segoe UI,Arial,sans-serif" font-size="13">' % (W, H, W, H),
         '<rect width="100%" height="100%" rx="10" fill="#0b1220"/>',
         '<text x="20" y="28" fill="#e6edf7" font-size="15" font-weight="bold">%s: post-route results, %s</text>' % (html.escape(name), html.escape(PART)),
         '<text x="20" y="46" fill="#7f93b5" font-size="11">out-of-context, default parameters, %.0f MHz clock constraint (Vivado 2026.2)</text>' % r["mhz"]]
    # utilisation bars
    y = 74
    o.append('<text x="20" y="%d" fill="#9db4d8" font-size="12" font-weight="bold">Device utilisation</text>' % (y - 10))
    rows = [("LUT", r["lut"]), ("FF", r["ff"]), ("DSP", r["dsp"]), ("BRAM", r["bram"])]
    for k, (lab, (used, avail)) in enumerate(rows):
        yy = y + k * 30
        pct = 100.0 * used / avail if avail else 0
        o.append('<text x="20" y="%d" fill="#9db4d8">%s</text>' % (yy + 14, lab))
        o.append('<rect x="70" y="%d" width="250" height="16" rx="4" fill="#13203a"/>' % (yy + 2))
        o.append('<rect x="70" y="%d" width="%.1f" height="16" rx="4" fill="#4ad6c0"/>' % (yy + 2, max(2.0, 2.5 * min(pct, 100)) if used else 0))
        used_s = ("%g" % used)
        o.append('<text x="330" y="%d" fill="#e6edf7">%s <tspan fill="#7f93b5">(%.2f%%)</tspan></text>' % (yy + 14, used_s, pct))
    # Fmax gauge
    gx, gw = 470, 260
    o.append('<text x="%d" y="64" fill="#9db4d8" font-size="12" font-weight="bold">Clock speed</text>' % gx)
    fm = min(r["fmax"], CAP)
    scale = gw / 1000.0
    o.append('<rect x="%d" y="86" width="%d" height="22" rx="5" fill="#13203a"/>' % (gx, gw))
    o.append('<rect x="%d" y="86" width="%.1f" height="22" rx="5" fill="%s"/>' % (gx, fm * scale, "#4ad6c0" if r["wns"] >= 0 else "#e0605a"))
    tx = gx + r["mhz"] * scale
    o.append('<line x1="%.1f" y1="78" x2="%.1f" y2="118" stroke="#ffd166" stroke-width="2" stroke-dasharray="4 3"/>' % (tx, tx))
    o.append('<text x="%.1f" y="132" fill="#ffd166" text-anchor="middle" font-size="11">target %.0f MHz</text>' % (tx, r["mhz"]))
    label = ("&gt;%d MHz" % CAP) if r["fmax"] > CAP else ("%.0f MHz" % r["fmax"])
    o.append('<text x="%d" y="160" fill="#e6edf7" font-size="22" font-weight="bold">%s</text>' % (gx, label))
    o.append('<text x="%d" y="180" fill="#7f93b5" font-size="11">estimated Fmax (capped at %d MHz)</text>' % (gx, CAP))
    ok = r["wns"] >= 0
    o.append('<text x="%d" y="208" fill="%s" font-size="13" font-weight="bold">%s</text>' % (gx, "#4ad6c0" if ok else "#e0605a",
             ("Timing met: WNS %+.3f ns" % r["wns"]) if ok else ("Timing NOT met: WNS %+.3f ns" % r["wns"])))
    o.append('<text x="20" y="%d" fill="#5d7094" font-size="10.5">LUT/FF/DSP/BRAM = used / available on the part. Fmax = 1 / (clock period - WNS). Indicative: depends on part, tool version and parameters.</text>' % (H - 12))
    o.append("</svg>")
    return "\n".join(o)


def overview(rows, mhz):
    rows = sorted(rows, key=lambda x: -x[1]["fmax"])
    RH, LM, W = 20, 140, 820
    H = 70 + RH * len(rows)
    sc = (W - LM - 60) / CAP
    o = ['<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 %d %d" width="%d" height="%d" font-family="Segoe UI,Arial,sans-serif" font-size="12">' % (W, H, W, H),
         '<rect width="100%" height="100%" rx="10" fill="#0b1220"/>',
         '<text x="20" y="26" fill="#e6edf7" font-size="15" font-weight="bold">Estimated Fmax of every core (basic edition), post-route</text>',
         '<text x="20" y="44" fill="#7f93b5" font-size="11">%s, constraint %.0f MHz, default parameters; bars capped at %d MHz</text>' % (html.escape(PART), mhz, CAP)]
    for k, (n, r) in enumerate(rows):
        y = 60 + k * RH
        fm = min(r["fmax"], CAP)
        o.append('<text x="%d" y="%d" fill="#9db4d8" text-anchor="end">%s</text>' % (LM - 8, y + 13, html.escape(n)))
        o.append('<rect x="%d" y="%d" width="%.1f" height="13" rx="3" fill="%s"/>' % (LM, y + 3, fm * sc, "#4ad6c0" if r["wns"] >= 0 else "#e0605a"))
        o.append('<text x="%.1f" y="%d" fill="#e6edf7" font-size="11">%s</text>' % (LM + fm * sc + 6, y + 13, ("&gt;%d" % CAP) if r["fmax"] > CAP else "%.0f" % r["fmax"]))
    tx = LM + mhz * sc
    o.append('<line x1="%.1f" y1="52" x2="%.1f" y2="%d" stroke="#ffd166" stroke-width="2" stroke-dasharray="4 3"/>' % (tx, tx, H - 8))
    o.append('<text x="%.1f" y="%d" fill="#ffd166" font-size="11">%.0f MHz target</text>' % (tx + 4, H - 12, mhz))
    o.append("</svg>")
    return "\n".join(o)


def main():
    mhz = 300.0
    if "--mhz" in sys.argv:
        mhz = float(sys.argv[sys.argv.index("--mhz") + 1])
    rows = []
    for d in sorted(IP.iterdir()):
        r = measure(d.name, mhz)
        if not r:
            continue
        (d / "docs").mkdir(exist_ok=True)
        (d / "docs" / "fig_performance.svg").write_text(card(d.name, r), encoding="utf-8")
        rows.append((d.name, r))
    (ROOT / "docs").mkdir(exist_ok=True)
    (ROOT / "docs" / "fmax_all.svg").write_text(overview(rows, mhz), encoding="utf-8")
    md = ["# Measured results", "",
          "Post-route, out-of-context Vivado 2026.2 runs for **%s** with a %.0f MHz clock constraint, default parameters of each core's primary module. "
          "Fmax = 1 / (period - WNS), shown as `>%d` when it exceeds what a clock tree can use. Indicative figures, not sign-off numbers." % (PART, mhz, CAP), "",
          "![Fmax of every core](fmax_all.svg)", "",
          "| IP | LUT | FF | DSP | BRAM | WNS @ %.0f MHz (ns) | Est. Fmax (MHz) | Timing |" % mhz, "|---|---:|---:|---:|---:|---:|---:|---|"]
    for n, r in sorted(rows):
        md.append("| %s | %g | %g | %g | %g | %+.3f | %s | %s |" % (n, r["lut"][0], r["ff"][0], r["dsp"][0], r["bram"][0], r["wns"],
                  (">%d" % CAP) if r["fmax"] > CAP else "%.0f" % r["fmax"], "met" if r["wns"] >= 0 else "**not met**"))
    met = sum(1 for _, r in rows if r["wns"] >= 0)
    md += ["", "%d of %d measured cores meet %.0f MHz." % (met, len(rows), mhz), ""]
    (ROOT / "docs" / "PERFORMANCE.md").write_text("\n".join(md), encoding="utf-8")
    json.dump({n: r for n, r in rows}, open(REP / "results.json", "w"), indent=1)
    # guide sections
    for n, r in rows:
        g = IP / n / "docs" / "USER_GUIDE.md"
        if not g.exists():
            continue
        txt = g.read_text(encoding="utf-8")
        wave = (IP / n / "docs" / "fig_waveform.svg").exists()
        sec = ["<!-- perf:begin -->", "## Performance", "",
               "Measured with Vivado 2026.2, out-of-context, post-route, on %s, default parameters, %.0f MHz constraint." % (PART, r["mhz"]), "",
               "![Performance of %s](fig_performance.svg)" % n, "",
               "| LUT | FF | DSP | BRAM | WNS (ns) | Est. Fmax |", "|---:|---:|---:|---:|---:|---:|",
               "| %g | %g | %g | %g | %+.3f | %s |" % (r["lut"][0], r["ff"][0], r["dsp"][0], r["bram"][0], r["wns"],
                                                       (">%d MHz" % CAP) if r["fmax"] > CAP else "%.0f MHz" % r["fmax"]), "",
               "Timing is %s at %.0f MHz. Numbers change with the parameters, the part and the tool version; re-run `vivado/synth_ooc.tcl` for your configuration." % ("**met**" if r["wns"] >= 0 else "**not met**", r["mhz"]), ""]
        if wave:
            sec += ["### Simulated waveform", "", "Taken from this core's own testbench (Icarus Verilog), busiest 36-clock window:", "",
                    "![Waveform of %s](fig_waveform.svg)" % n, ""]
        sec.append("<!-- perf:end -->")
        block = "\n".join(sec)
        if "<!-- perf:begin -->" in txt:
            txt = re.sub(r"<!-- perf:begin -->.*?<!-- perf:end -->", lambda m: block, txt, flags=re.S)
        else:
            txt = txt.rstrip("\n") + "\n\n" + block + "\n"
        txt = txt.replace(" Synthesis results are not yet published.", "")
        txt = re.sub(r"\s*Simulation only \(Icarus Verilog\); not synthesised\.", " Simulation with Icarus Verilog; see Performance for the Vivado results.", txt)
        g.write_text(txt, encoding="utf-8")
    print("%d cores, %d meet %.0f MHz" % (len(rows), met, mhz))


if __name__ == "__main__":
    main()
