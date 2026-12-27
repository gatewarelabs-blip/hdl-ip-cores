# vga_timing - User Guide

## Overview
Generates horizontal and vertical sync, a data-enable signal and the pixel coordinates for a VGA-style display.
`vga_pattern` draws eight colour bars with a white border so you can check your board and monitor. VGA only; this
core does not produce HDMI or DVI signals.

## Parameters of vga_timing
| Name | Default | Description |
|---|---|---|
| `H_ACTIVE, H_FP, H_SYNC, H_BP` | 640, 16, 96, 48 | Horizontal timing in pixels |
| `V_ACTIVE, V_FP, V_SYNC, V_BP` | 480, 10, 2, 33 | Vertical timing in lines |
| `HS_POL, VS_POL` | 0, 0 | Sync level during the pulse |
| `CW` | 12 | Coordinate width |
| `TARGET` | "FPGA" | No difference in this core |

Other modes (take the exact numbers from the monitor standard):
| Mode | Pixel clock | H (active, fp, sync, bp) | V (active, fp, sync, bp) | Sync polarity |
|---|---|---|---|---|
| 800x600 @ 60 | 40 MHz | 800, 40, 128, 88 | 600, 1, 4, 23 | positive |
| 1024x768 @ 60 | 65 MHz | 1024, 24, 136, 160 | 768, 3, 6, 29 | negative |

Only the default 640x480 mode (full frame) and a tiny positive-polarity mode are simulated.

## Ports
| Port | Description |
|---|---|
| `clk`, `rst` | Clock, synchronous reset (active high) |
| `en` | Pixel clock enable |
| `hsync`, `vsync`, `de` | Registered sync and visible-area flags |
| `x`, `y` | Pixel coordinate, valid while `de` is high |
| `line_start`, `frame_start` | Flags for the first pixel |

Outputs refer to the same pixel and change on clocks where `en` is high.

## Checking a picture without a monitor (vga_signature)
| Port | Description |
|---|---|
| `clk`, `rst`, `en` | As for `vga_timing` |
| `de`, `vsync`, `rgb[11:0]` | Aligned with each other, e.g. `de_o`, `vsync_o`, `{r, g, b}` of `vga_pattern` |
| `signature`, `valid`, `frames` | CRC-32 of the last frame, update pulse, frame counter |

Parameter `VS_POL` must match the vsync polarity. The first signature after reset may cover a partial frame.
Expected value in Python, for `pixels` in scan order as 12-bit numbers 0xRGB:
```python
import zlib
print(hex(zlib.crc32(b"".join(p.to_bytes(2, "little") for p in pixels))))
```

## Student example: colour bars on a 100 MHz board
```verilog
reg [1:0] div = 0; always @(posedge clk) div <= div + 1;
wire pix = (div == 0);                       // 25 MHz, about 59.5 Hz refresh
wire hs, vs, de; wire [11:0] x, y;
vga_timing  t (.clk(clk), .rst(rst), .en(pix), .hsync(hs), .vsync(vs), .de(de), .x(x), .y(y),
               .line_start(), .frame_start());
vga_pattern p (.clk(clk), .en(pix), .hsync_i(hs), .vsync_i(vs), .de(de), .x(x), .y(y),
               .hsync_o(vga_hs), .vsync_o(vga_vs), .r(vga_r), .g(vga_g), .b(vga_b));
```
To draw your own picture, replace `vga_pattern`: compute a colour from `x` and `y`, register it, and delay the two
syncs by the same number of pixel clocks.

## Limitations
The timing is fixed at build time. No frame buffer. Not tried on a board or monitor.

## Verification
`tb/tb_vga_timing.v` checks every pixel of one full 640x480 frame (sync, `de`, coordinates, markers, bar colours and delayed syncs) and a small mode with random `en`.

Run `python scripts/run_tests.py vga_timing`, and `python scripts/run_tests.py --target ASIC vga_timing` for the ASIC setting.

<!-- perf:begin -->
## Performance

Measured with Vivado 2026.2, out-of-context, post-route, on xcau10p-ffvb676-2-e (Artix UltraScale+, speed grade -2), default parameters, 300 MHz constraint.

![Performance of vga_timing](fig_performance.svg)

| LUT | FF | DSP | BRAM | WNS (ns) | Est. Fmax |
|---:|---:|---:|---:|---:|---:|
| 18 | 53 | 0 | 0 | +2.154 | >800 MHz |

Timing is **met** at 300 MHz. Numbers change with the parameters, the part and the tool version; re-run `vivado/synth_ooc.tcl` for your configuration.

### Simulated waveform

Taken from this core's own testbench (Icarus Verilog), busiest 36-clock window:

![Waveform of vga_timing](fig_waveform.svg)

<!-- perf:end -->

### Other modules of this core

Same part, tool and 300 MHz constraint.

| Module | LUT | FF | WNS (ns) | Est. Fmax |
|---|---:|---:|---:|---:|
| vga_pattern | 16 | 6 | n/a | n/a |
| vga_signature | 78 | 82 | +2.151 | >800 MHz |

n/a: the module has no register-to-register path, so an out-of-context run has nothing to time.
