#!/usr/bin/env python3
"""Draws the figures of the user guide.

usage: python ip/mlkem/docs/make_figs.py          (iverilog on PATH)

fig_architecture.svg  block diagram
fig_timeline.svg      what the core does in every clock of one KeyGen, Encaps and Decaps (ML-KEM-768),
                      recorded from a simulation of the testbench, nothing drawn by hand
It also prints the cycle breakdown used in the guide.
"""
import pathlib, subprocess, tempfile

DOCS = pathlib.Path(__file__).resolve().parent
IPDIR = DOCS.parent
BG, FG, DIM = "#0b1220", "#e6edf7", "#6f84a8"
CATS = ["sampling (hash)", "hashing", "NTT / INTT", "multiply", "decode", "encode", "copy, compare, wipe"]
COL = ["#7c6cf0", "#3ea6ff", "#2fd08a", "#f0b429", "#f27a54", "#e05299", "#8392ad"]

MONITOR = """`timescale 1ns/1ps
module mon;
    integer cat, prev = -1, t = 0, start = 0, op = -1;
    reg [2:0] seen = 0;
    reg active = 0;
    always @(posedge tb_mlkem.clk) begin
        if (tb_mlkem.dut.busy) begin
            if (!active) begin active = 1; op = tb_mlkem.dut.opr; t = 0; start = 0; prev = -1; end
            case (tb_mlkem.dut.cmd)
                1: cat = tb_mlkem.dut.h_poly ? 0 : 1;
                2: cat = (tb_mlkem.dut.pcmd == 0 || tb_mlkem.dut.pcmd == 1) ? 2 : (tb_mlkem.dut.pcmd == 2) ? 3 : 6;
                7: cat = 4;
                3: cat = 5;
                0: cat = prev;
                default: cat = 6;
            endcase
            if (cat != prev && prev >= 0) begin
                if (!seen[op]) $display("SEG %0d %0d %0d %0d", op, prev, start, t);
                start = t;
            end
            if (prev < 0) start = t;
            prev = cat < 0 ? 6 : cat;
            t = t + 1;
        end else if (active) begin
            active = 0;
            if (!seen[op]) begin $display("SEG %0d %0d %0d %0d", op, prev, start, t); seen[op] = 1; end
            if (&seen) $finish;
        end
    end
endmodule
"""


def svg(w, h, body, title):
    return ('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 %d %d" width="%d" height="%d" '
            'font-family="Consolas,Menlo,monospace" font-size="12">\n<rect width="100%%" height="100%%" fill="%s"/>\n'
            '<text x="12" y="20" fill="%s" font-size="13" font-weight="bold">%s</text>\n%s</svg>\n'
            % (w, h, w, h, BG, FG, title, body))


def box(x, y, w, h, lines, colour):
    out = '<rect x="%d" y="%d" width="%d" height="%d" rx="6" fill="#121c30" stroke="%s" stroke-width="1.5"/>\n' % (x, y, w, h, colour)
    top = y + h / 2 - 8 * (len(lines) - 1) + 4
    for n, s in enumerate(lines):
        out += '<text x="%d" y="%d" fill="%s" text-anchor="middle" font-size="%d">%s</text>\n' % (
            x + w / 2, top + 16 * n, FG if n == 0 else DIM, 13 if n == 0 else 11, s)
    return out


def arrow(x1, y1, x2, y2):
    return ('<line x1="%d" y1="%d" x2="%d" y2="%d" stroke="%s" stroke-width="1.5" marker-end="url(#a)" '
            'marker-start="url(#b)"/>\n' % (x1, y1, x2, y2, DIM))


def architecture():
    b = ('<defs><marker id="a" markerWidth="8" markerHeight="8" refX="6" refY="3" orient="auto">'
         '<path d="M0,0 L6,3 L0,6 z" fill="%s"/></marker><marker id="b" markerWidth="8" markerHeight="8" refX="0" refY="3" '
         'orient="auto"><path d="M6,0 L0,3 L6,6 z" fill="%s"/></marker></defs>\n' % (DIM, DIM))
    b += box(20, 120, 110, 70, ["host", "64-bit port", "start / done"], DIM)
    b += box(180, 90, 160, 130, ["buffer RAM", "1024 x 64", "dk, ek, c, seeds, K"], COL[1])
    b += box(400, 40, 190, 70, ["Keccak sponge", "SHA3-256/512, SHAKE", "1 round per clock"], COL[0])
    b += box(400, 200, 190, 70, ["command sequencer", "FIPS 203 flows", "input checks"], COL[6])
    b += box(650, 40, 190, 70, ["unpack / sample", "ByteDecode, CBD,", "rejection sampling"], COL[4])
    b += box(650, 130, 190, 70, ["coefficient RAM", "2 banks by parity", "8 polynomials"], COL[2])
    b += box(650, 220, 190, 70, ["compress / pack", "ByteEncode, compare"], COL[5])
    b += box(880, 130, 150, 70, ["5 multipliers", "mod 3329", "butterfly, basemul"], COL[3])
    b += arrow(132, 155, 176, 155) + arrow(342, 110, 398, 80) + arrow(592, 75, 646, 75)
    b += arrow(745, 112, 745, 128) + arrow(745, 202, 745, 218) + arrow(842, 165, 876, 165)
    b += arrow(342, 200, 398, 232) + arrow(495, 198, 495, 114) 
    b += ('<polyline points="648,255 620,255 620,292 260,292 260,224" fill="none" stroke="%s" stroke-width="1.5" '
          'marker-end="url(#a)" marker-start="url(#b)"/>\n' % DIM)
    return svg(1050, 310, b, "mlkem: block diagram")


def record():
    files = [l.strip() for l in (IPDIR / "sim.f").read_text().splitlines() if l.strip()]
    with tempfile.TemporaryDirectory() as tmp:
        mon = pathlib.Path(tmp) / "mon.v"
        mon.write_text(MONITOR)
        out = str(pathlib.Path(tmp) / "a.vvp")
        subprocess.run(["iverilog", "-g2012", "-s", "tb_mlkem", "-s", "mon", "-o", out]
                       + [str(IPDIR / f) for f in files] + [str(mon)], check=True)
        text = subprocess.run(["vvp", out], capture_output=True, text=True, check=True).stdout
    segs = {0: [], 1: [], 2: []}
    for line in text.splitlines():
        if line.startswith("SEG "):
            op, cat, a, b = map(int, line.split()[1:])
            segs[op].append((cat, a, b))
    return segs


def timeline(segs):
    total = max(s[-1][2] for s in segs.values())
    x0, width = 90, 900
    body = ""
    for row, (op, name) in enumerate(((0, "KeyGen"), (1, "Encaps"), (2, "Decaps"))):
        y = 40 + 46 * row
        body += '<text x="12" y="%d" fill="%s">%s</text>\n' % (y + 20, FG, name)
        for cat, a, b in segs[op]:
            body += '<rect x="%.2f" y="%d" width="%.2f" height="30" fill="%s"/>\n' % (
                x0 + width * a / total, y, max(width * (b - a) / total, 0.3), COL[cat])
        end = segs[op][-1][2]
        body += '<text x="%.1f" y="%d" fill="%s" font-size="11">%d</text>\n' % (x0 + width * end / total + 6, y + 20, DIM, end)
    for t in range(0, total + 1, 5000):
        x = x0 + width * t / total
        body += '<text x="%.1f" y="192" fill="%s" text-anchor="middle" font-size="10">%d</text>\n' % (x, DIM, t)
    for n, (c, name) in enumerate(zip(COL, CATS)):
        x = 12 + 148 * n
        body += '<rect x="%d" y="206" width="10" height="10" fill="%s"/>\n' % (x, c)
        body += '<text x="%d" y="215" fill="%s" font-size="10">%s</text>\n' % (x + 14, DIM, name)
    return svg(1090, 228, body, "mlkem, ML-KEM-768: activity per clock, recorded in simulation (x axis: clocks)")


def main():
    (DOCS / "fig_architecture.svg").write_text(architecture(), newline="\n")
    segs = record()
    (DOCS / "fig_timeline.svg").write_text(timeline(segs), newline="\n")
    for op, name in enumerate(("KeyGen", "Encaps", "Decaps")):
        tot = segs[op][-1][2]
        share = [sum(b - a for c, a, b in segs[op] if c == n) for n in range(len(CATS))]
        print(name, tot, ", ".join("%s %d" % (CATS[n], v) for n, v in enumerate(share) if v))


if __name__ == "__main__":
    main()
