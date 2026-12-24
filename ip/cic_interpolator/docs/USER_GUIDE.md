# cic_interpolator - User Guide (basic edition)

## 1. Overview
Multiplier-free CIC (cascaded integrator-comb) interpolation filter: the counterpart of `cic_decimator`. N comb stages run at the low sample rate, the stream is zero-stuffed by the ratio R, and N integrator stages run at the high rate. It is the standard way to raise the sample rate in a transmit chain (see `duc`) before a DAC.

The **advanced edition** (commercial) makes R and the output scaling run-time inputs, adds rounding and saturation, and pipelines the output stage.

## 2. Parameters
| Name | Default | Meaning |
|---|---|---|
| W | 16 | Input width (signed) |
| N | 4 | Number of stages |
| R | 16 | Interpolation ratio, >= 2 |
| OUT_W | 16 | Output width (top OUT_W bits of the internal word) |

Internal width BW = W + (N-1)*ceil(log2 R). Wrap-around arithmetic is safe: the final result always fits.

## 3. Ports
| Port | Dir | Description |
|---|---|---|
| `clk`, `rst` | in | Clock, synchronous reset |
| `en` | in | High-rate sample strobe: one output sample per pulse (may have gaps) |
| `in_req` | out | High when the NEXT `en` pulse consumes `in_data`. Once per R pulses |
| `in_data[W-1:0]` | in | Low-rate input sample. Present the next sample and keep it stable while `in_req` is high |
| `out_valid` | out | One clock after every `en` pulse |
| `out_data[OUT_W-1:0]` | out | Interpolated sample |

This pull style needs no FIFO: the source simply watches `in_req`. If `en` is high on every clock, a new input sample is needed every R clocks.

## 4. Gain and latency
DC gain is R^(N-1) (the zero stuffing removes one factor of R). The output is the top OUT_W bits of the BW-bit word, so with R a power of two and OUT_W = W the net gain is exactly 1. For other R the gain is R^(N-1) / 2^((N-1)*ceil(log2 R)), below 1. Truncation, no rounding.
Latency: N low-rate samples in the comb section plus N+1 clocks in the integrators (the filter has a fixed delay; it does not depend on gaps in `en`).

## 5. Notes
- The sinc^N response has droop in the passband and images around multiples of the input rate; follow with a compensating FIR at the low rate (`fir_filter`) and an analog reconstruction filter.
- Every stage is one add or subtract per clock, so the core runs at the full fabric clock.

## 6. Verification
`tb/tb_cic_interpolator.v`, for (N, R) = (3,4), (4,16), (2,8), (1,5), (3,2): the impulse response is compared with the N-fold convolution of a length-R boxcar (this fixes the delay D), then a random sequence with random gaps in `en` is compared bit-exactly with the integer model y[m] = (sum x[n]*h[m - n*R - D]) >> ((N-1)*ceil(log2 R)). Deliberately broken versions (no zero stuffing, wrong register width) were confirmed to fail. Run: `python scripts/run_tests.py cic_interpolator`.

## 7. Limitations
Fixed ratio per instance; differential delay 1; truncation, no rounding or saturation.

## FPGA and ASIC target
Every module has a `TARGET` parameter (`"FPGA"` by default, or `"ASIC"`). It is passed down to sub-modules. For this core the logic is the same for both targets: the RTL is plain synchronous Verilog with no vendor primitives, no latches and no `initial` blocks. Run `python scripts/run_tests.py --target ASIC cic_interpolator` to repeat the tests in ASIC mode.

<!-- perf:begin -->
## Performance

Measured with Vivado 2026.2, out-of-context, post-route, on xcau10p-ffvb676-2-e (Artix UltraScale+, speed grade -2), default parameters, 300 MHz constraint.

![Performance of cic_interpolator](fig_performance.svg)

| LUT | FF | DSP | BRAM | WNS (ns) | Est. Fmax |
|---:|---:|---:|---:|---:|---:|
| 218 | 308 | 0 | 0 | +2.027 | 766 MHz |

Timing is **met** at 300 MHz. Numbers change with the parameters, the part and the tool version; re-run `vivado/synth_ooc.tcl` for your configuration.

### Simulated waveform

Taken from this core's own testbench (Icarus Verilog), busiest 36-clock window:

![Waveform of cic_interpolator](fig_waveform.svg)

<!-- perf:end -->
