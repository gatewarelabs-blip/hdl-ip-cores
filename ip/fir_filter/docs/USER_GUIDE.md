# fir_filter - User Guide (basic edition)

## 1. Overview
N-tap FIR filter in transposed form with constant coefficients. Every tap is one multiplier, one adder and one register, which maps to a single DSP slice per tap and keeps the input fan-out the only wide net. Full-precision accumulation, then scaling with round-half-up and saturation.

The **advanced edition** (commercial) adds run-time coefficient reload and run-time output scaling.

## 2. Parameters
| Name | Default | Meaning |
|---|---|---|
| N | 8 | Taps |
| W | 16 | Input width (signed) |
| CW | 16 | Coefficient width (signed) |
| OUT_W | 16 | Output width |
| SHIFT | 15 | Output = accumulator / 2^SHIFT |
| COEFFS | all zero | Packed coefficients, tap i at `COEFFS[i*CW +: CW]`. Tap 0 multiplies the newest sample |

Accumulator width = W + CW + ceil(log2 N).

## 3. Ports
`clk`, `rst`, `in_valid` (clock enable), `in_data[W-1:0]`, `out_valid` (one clock after `in_valid`), `out_data[OUT_W-1:0]`.

## 4. Usage
Choose coefficients scaled so that unity gain equals 2^SHIFT (Q1.15: SHIFT = 15). Symmetric coefficient sets are not folded in the basic edition. Constant coefficients let the synthesis tool simplify the multipliers (zeros, powers of two).

## 5. Verification
`tb/tb_fir_filter.v`: 9-tap symmetric filter, 3000 random samples with valid gaps, and full-scale bursts to exercise saturation, compared bit-exactly with an integer reference model. Run: `python scripts/run_tests.py fir_filter`.

## 6. Limitations
Coefficients are fixed at build time; no symmetry folding or decimation; one sample per clock.

## FPGA and ASIC target
Every module has a `TARGET` parameter (`"FPGA"` by default, or `"ASIC"`). It is passed down to sub-modules. For this core the logic is the same for both targets: the RTL is plain synchronous Verilog with no vendor primitives, no latches and no `initial` blocks. Run `python scripts/run_tests.py --target ASIC fir_filter` to repeat the tests in ASIC mode.

<!-- perf:begin -->
## Performance

Measured with Vivado 2026.2, out-of-context, post-route, on xcau10p-ffvb676-2-e (Artix UltraScale+, speed grade -2), default parameters, 300 MHz constraint.

![Performance of fir_filter](fig_performance.svg)

| LUT | FF | DSP | BRAM | WNS (ns) | Est. Fmax |
|---:|---:|---:|---:|---:|---:|
| 38 | 1 | 16 | 0 | +2.446 | >800 MHz |

Timing is **met** at 300 MHz. Numbers change with the parameters, the part and the tool version; re-run `vivado/synth_ooc.tcl` for your configuration.

### Simulated waveform

Taken from this core's own testbench (Icarus Verilog), busiest 36-clock window:

![Waveform of fir_filter](fig_waveform.svg)

<!-- perf:end -->

## Coefficient design tool

`tools/fir_design.py` (Python 3, standard library only) designs a low-pass, high-pass or band-pass filter,
rounds it to the core's coefficient width, and writes the parameters and instance ready to paste.

```
python tools/fir_design.py lowpass --fs 100e6 --cutoff 5e6 --transition 2e6 --atten 60 --check
```

| Output | Content |
|---|---|
| `fir_coeffs.vh` | `FIR_N`, `FIR_CW`, `FIR_SHIFT`, `FIR_COEFFS` and a commented instance |
| `fir_response.svg` | frequency response, floating point against fixed point |
| screen | tap count, pass-band deviation and stop-band attenuation measured after rounding |

`--check` needs Icarus Verilog: it simulates the RTL with random and full-scale data and compares every
output sample with the same arithmetic in Python. The method is a Kaiser-windowed sinc, which is simple and
predictable but uses more taps than an equiripple (Parks-McClellan) design. The tool warns when the rounded
coefficients miss the requested attenuation.

