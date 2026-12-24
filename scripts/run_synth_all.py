#!/usr/bin/env python3
"""Run out-of-context Vivado synthesis for every IP and print a summary table.

Usage:  python scripts/run_synth_all.py [ip ...] [--part xc7a35tcpg236-1] [--mhz 300]

Needs `vivado` on PATH and a valid licence (XILINXD_LICENSE_FILE if it is not in
~/.Xilinx). Reports are written to build/reports/<ip>/ (see vivado/synth_ooc.tcl);
a summary lands in build/reports/summary.md. Results are for the DEFAULT parameters
of each core, one clock constraint, no placement - they are an indication, not a
signed-off number.
"""
import argparse, os, re, subprocess, sys, time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def parse(rpt_dir, period):
    res = {"lut": "-", "ff": "-", "bram": "-", "dsp": "-", "wns": None}
    try:
        u = open(os.path.join(rpt_dir, "utilization.rpt")).read()
        for key, pat in (("lut", r"\|\s*(?:Slice|CLB) LUTs\*?\s*\|\s*(\d+)"),
                         ("ff", r"\|\s*(?:Slice|CLB) Registers\s*\|\s*(\d+)"),
                         ("bram", r"\|\s*Block RAM Tile\s*\|\s*([\d.]+)"),
                         ("dsp", r"\|\s*DSPs\s*\|\s*(\d+)")):
            m = re.search(pat, u)
            if m:
                res[key] = m.group(1)
    except OSError:
        pass
    try:
        t = open(os.path.join(rpt_dir, "timing.rpt")).read()
        m = re.search(r"WNS\(ns\).*?\n\s*-+.*?\n\s*(-?\d+\.\d+)", t, re.S)
        if m:
            res["wns"] = float(m.group(1))
    except OSError:
        pass
    return res


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("ips", nargs="*")
    ap.add_argument("--part", default="xc7a35tcpg236-1")
    ap.add_argument("--mhz", type=float, default=300.0)
    a = ap.parse_args()
    ips = a.ips or sorted(d for d in os.listdir(os.path.join(ROOT, "ip"))
                          if os.path.isfile(os.path.join(ROOT, "ip", d, "ip.tcl")))
    period = 1000.0 / a.mhz
    rows, fails = [], 0
    work = os.path.join(ROOT, "build", "work")
    os.makedirs(work, exist_ok=True)
    for ip in ips:
        t0 = time.time()
        cmd = ["vivado", "-mode", "batch", "-nojournal", "-log", os.path.join(work, ip + ".log"),
               "-source", os.path.join(ROOT, "vivado", "synth_ooc.tcl"),
               "-tclargs", ip, a.part, str(a.mhz)]
        p = subprocess.run(cmd, cwd=work, capture_output=True, text=True, shell=(os.name == "nt"))
        r = parse(os.path.join(ROOT, "build", "reports", ip), period)
        ok = p.returncode == 0 and r["wns"] is not None and r["wns"] >= 0
        fails += 0 if ok else 1
        fmax = "-" if r["wns"] is None else "%.0f" % (1000.0 / (period - r["wns"]))
        rows.append((ip, r["lut"], r["ff"], r["bram"], r["dsp"], fmax, "ok" if ok else "FAILED"))
        print("%-16s LUT %-6s FF %-6s BRAM %-4s DSP %-3s Fmax %-5s %s (%.0fs)" %
              (ip, r["lut"], r["ff"], r["bram"], r["dsp"], fmax, "ok" if ok else "FAILED", time.time() - t0),
              flush=True)
    out = ["| IP | LUT | FF | BRAM | DSP | Fmax MHz (post-route) | status |", "|---|---|---|---|---|---|---|"]
    out += ["| " + " | ".join(r) + " |" for r in rows]
    path = os.path.join(ROOT, "build", "reports", "summary.md")
    os.makedirs(os.path.dirname(path), exist_ok=True)
    open(path, "w").write("\n".join(out) + "\n")
    print("summary:", path)
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
