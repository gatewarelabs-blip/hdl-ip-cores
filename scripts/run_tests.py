#!/usr/bin/env python3
"""Run every IP testbench with Icarus Verilog (open-source, no Vivado needed).

usage:  python scripts/run_tests.py [ip_name ...]
Each ip/<name>/sim.f lists files (relative to the ip dir); the last one is the
testbench. A test passes when the simulation prints "TEST PASSED".
"""
import pathlib, subprocess, sys, shutil, tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
IP = ROOT / "ip"


def run(name):
    """Runs every sim*.f of the IP (sim.f = main testbench, sim_<x>.f = extra ones)."""
    d = IP / name
    lists = sorted(d.glob("sim*.f"))
    if not lists:
        return None
    return all([run_one(name, d, f) for f in lists])


def run_one(name, d, sim_f):
    files = [str((d / l.strip()).resolve()) for l in sim_f.read_text().splitlines() if l.strip()]
    tb = pathlib.Path(files[-1]).stem
    with tempfile.TemporaryDirectory() as tmp:
        out = pathlib.Path(tmp) / "sim.vvp"
        c = subprocess.run(["iverilog", "-g2012", "-Wall", "-s", tb, "-o", str(out), *files],
                           capture_output=True, text=True)
        if c.returncode:
            print(c.stdout + c.stderr)
            return False
        r = subprocess.run(["vvp", str(out)], capture_output=True, text=True, timeout=600)
    text = r.stdout
    ok = "TEST PASSED" in text and "TEST FAILED" not in text and "TIMEOUT" not in text
    last = [l for l in text.splitlines() if "TEST" in l or "TIMEOUT" in l]
    print(f"{'PASS' if ok else 'FAIL'}  {name:14s} {last[-1] if last else ''}")
    if not ok:
        print(text[-2000:])
    return ok


def main():
    if not shutil.which("iverilog"):
        sys.exit("iverilog not found in PATH (https://bleyer.org/icarus/ or `apt install iverilog`)")
    names = sys.argv[1:] or sorted(p.name for p in IP.iterdir() if list(p.glob("sim*.f")))
    results = [run(n) for n in names]
    sys.exit(0 if all(r for r in results if r is not None) else 1)


if __name__ == "__main__":
    main()
