# cic_decimator - User Guide (basic edition)

## 1. Overview
Multiplier-free CIC (cascaded integrator-comb) decimation filter with N stages, differential delay 1 and a compile-time decimation ratio R. Integrators run at the input rate, combs at the output rate. Typically used after a mixer (see `ddc`) to cut the sample rate cheaply.

The **advanced edition** (commercial) makes R and the output scaling run-time inputs and adds rounding and saturation.

## 2. Parameters
| Name | Default | Meaning |
|---|---|---|
| W | 16 | Input width (signed) |
| N | 4 | Number of stages |
| R | 16 | Decimation ratio, >= 2 |
| OUT_W | 16 | Output width (top OUT_W bits of the internal word) |

Internal width BW = W + N*ceil(log2 R) (Hogenauer growth, wrap-around arithmetic is safe).

## 3. Ports
`clk`, `rst`, `in_valid` (clock enable), `in_data[W-1:0]`, `out_valid` (one pulse per R valid inputs), `out_data[OUT_W-1:0]`.

## 4. Gain
DC gain is R^N. The output is the top OUT_W bits of the BW-bit result, so the net gain is R^N / 2^(BW-OUT_W). With R a power of two and OUT_W = W the gain is exactly 1. Otherwise scale downstream. Truncation, no rounding.

## 5. Notes
- CIC magnitude response has passband droop and aliasing around multiples of fs_out; follow with a compensating FIR (`fir_filter`).
- Latency: one input-rate register plus N comb stages after each decimation point.

## 6. Verification
`tb/tb_cic_decimator.v`: R = 2, 3, 5, 8 with N = 3: impulse response compared with the convolution of N boxcars (any decimation phase), random input compared with direct convolution, DC step settles to R^N times the amplitude, random valid gaps. Run: `python scripts/run_tests.py cic_decimator`.

## 7. Limitations
Fixed ratio per instance; differential delay 1; no output rounding or saturation.

## Counterpart
Counterpart: `cic_interpolator` raises the sample rate with the same filter structure (used in `duc`).

## FPGA and ASIC target
Every module has a `TARGET` parameter (`"FPGA"` by default, or `"ASIC"`). It is passed down to sub-modules. For this core the logic is the same for both targets: the RTL is plain synchronous Verilog with no vendor primitives, no latches and no `initial` blocks. Run `python scripts/run_tests.py --target ASIC cic_decimator` to repeat the tests in ASIC mode.

<!-- perf:begin -->
## Performance

Measured with Vivado 2026.2, out-of-context, post-route, on xcau10p-ffvb676-2-e (Artix UltraScale+, speed grade -2), default parameters, 300 MHz constraint.

![Performance of cic_decimator](fig_performance.svg)

| LUT | FF | DSP | BRAM | WNS (ns) | Est. Fmax |
|---:|---:|---:|---:|---:|---:|
| 260 | 410 | 0 | 0 | +2.342 | >800 MHz |

Timing is **met** at 300 MHz. Numbers change with the parameters, the part and the tool version; re-run `vivado/synth_ooc.tcl` for your configuration.

### Simulated waveform

Taken from this core's own testbench (Icarus Verilog), busiest 36-clock window:

![Waveform of cic_decimator](fig_waveform.svg)

<!-- perf:end -->
