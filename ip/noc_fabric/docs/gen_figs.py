#!/usr/bin/env python3
"""Draws fig_fabric.svg (block diagram) and fig_latency.svg from measured results.

usage: python gen_figs.py perf.txt        (the PERF lines printed by tb/perf_noc_fabric.v)
"""
import pathlib, re, sys

OUT = pathlib.Path(__file__).resolve().parent
FONT = 'font-family="Segoe UI,Arial,sans-serif"'


def svg(w, h, body):
    return ('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 %d %d" width="%d" height="%d" %s>'
            '<rect width="%d" height="%d" fill="#ffffff"/>%s</svg>\n' % (w, h, w, h, FONT, w, h, body))


def text(x, y, s, size=12, anchor="middle", fill="#1f2933"):
    return '<text x="%g" y="%g" font-size="%d" text-anchor="%s" fill="%s">%s</text>' % (x, y, size, anchor, fill, s)


def line(x1, y1, x2, y2, color="#52606d", width=1.5, dash=""):
    return '<line x1="%g" y1="%g" x2="%g" y2="%g" stroke="%s" stroke-width="%g"%s/>' % (
        x1, y1, x2, y2, color, width, ' stroke-dasharray="%s"' % dash if dash else "")


def rect(x, y, w, h, fill, stroke="#52606d"):
    return '<rect x="%g" y="%g" width="%g" height="%g" rx="5" fill="%s" stroke="%s"/>' % (x, y, w, h, fill, stroke)


def diagram():
    b = text(300, 22, "noc_fabric, W x H = 3 x 3 (node n = y*W + x)", 15)
    pos = lambda x, y: (90 + x * 180, 250 - y * 90)
    for y in range(3):
        for x in range(3):
            cx, cy = pos(x, y)
            if x < 2:
                b += line(cx + 35, cy, cx + 145, cy)
            if y < 2:
                b += line(cx, cy - 22, cx, cy - 68)
            b += rect(cx - 35, cy - 22, 70, 44, "#dbeafe")
            b += text(cx, cy - 3, "router", 12) + text(cx, cy + 13, "n = %d" % (y * 3 + x), 11)
            b += line(cx + 35, cy + 14, cx + 55, cy + 32, "#b45309")
            b += text(cx + 68, cy + 42, "s_ / m_", 10, fill="#b45309")
    b += text(300, 325, "Every link: flit + valid + VC number forward, one credit pulse per VC backward", 12)
    return svg(600, 340, b)


def latency(rows):
    rows = sorted(rows, key=lambda r: r["bg"])
    x0, y0, w, h = 70, 40, 470, 240
    xmax = max(r["bg"] + r["fg"] for r in rows) / 1000.0
    ymax = 200.0
    px = lambda load: x0 + w * load / xmax
    py = lambda lat: y0 + h - h * min(lat, ymax) / ymax
    b = text(x0 + w / 2, 22, "4x4 mesh, uniform random, 4-flit packets, simulated", 14)
    for i in range(0, 201, 50):
        b += line(x0, py(i), x0 + w, py(i), "#e4e7eb", 1) + text(x0 - 8, py(i) + 4, str(i), 11, "end")
    for i in range(int(xmax * 10) + 1):
        b += text(px(i / 10.0), y0 + h + 16, "%.1f" % (i / 10.0), 11)
    b += line(x0, y0 + h, x0 + w, y0 + h) + line(x0, y0, x0, y0 + h)
    b += text(x0 + w / 2, y0 + h + 36, "total offered load (flits per node per clock)")
    b += '<g transform="rotate(-90 20 %d)">%s</g>' % (y0 + h / 2, text(20, y0 + h / 2, "mean packet latency (clocks)"))
    for key, color, name, ly in (("lat0", "#b45309", "class 0 (background)", 58), ("lat1", "#1d4ed8", "class 1 (high, fixed 0.05)", 76)):
        pts = [(px((r["bg"] + r["fg"]) / 1000.0), py(r[key]), r[key]) for r in rows]
        b += '<polyline fill="none" stroke="%s" stroke-width="2" points="%s"/>' % (
            color, " ".join("%g,%g" % p[:2] for p in pts))
        for x, y, v in pts:
            b += '<circle cx="%g" cy="%g" r="3.5" fill="%s"/>' % (x, y, color)
            if v > ymax:
                b += text(x, y - 6, str(v), 10, fill=color)
        b += line(x0 + 14, ly - 4, x0 + 40, ly - 4, color, 3) + text(x0 + 46, ly, name, 12, "start")
    return svg(580, 340, b)


if __name__ == "__main__":
    (OUT / "fig_fabric.svg").write_text(diagram(), encoding="utf-8")
    if len(sys.argv) > 1:
        rows = {}
        for ln in open(sys.argv[1]):
            if ln.startswith("PERF"):
                r = {k: int(v) for k, v in re.findall(r"(\w+)=(\d+)", ln)}
                rows[r["bg"]] = r
        (OUT / "fig_latency.svg").write_text(latency(list(rows.values())), encoding="utf-8")
