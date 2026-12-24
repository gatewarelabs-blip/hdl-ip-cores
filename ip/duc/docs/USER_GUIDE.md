# duc - User Guide (basic edition)

## 1. Overview
Digital up-converter: the transmit-side counterpart of `ddc`. Complex baseband I/Q at a low rate is interpolated by a CIC filter and mixed with a quadrature NCO to a real IF or RF signal:

    out[n] = I[n]*cos(theta[n]) - Q[n]*sin(theta[n])

Typical use: baseband modem -> `fir_filter` (pulse shaping, CIC droop compensation) -> `duc` -> DAC.

The **advanced edition** (commercial) makes the interpolation ratio and scaling run-time inputs, adds a programmable LO phase offset and a complex (I/Q) output for quadrature DACs.

## 2. Parameters
| Name | Default | Meaning |
|---|---|---|
| W | 16 | Sample width (signed) |
| PHW | 32 | NCO phase accumulator width (frequency resolution f_clk/2^PHW) |
| ITER | 16 | CORDIC iterations in the NCO (spur level, latency) |
| CIC_N | 4 | CIC stages |
| CIC_R | 16 | Interpolation ratio (power of two gives unity gain) |

## 3. Ports
| Port | Dir | Description |
|---|---|---|
| `clk`, `rst` | in | Clock, synchronous reset |
| `ftw[PHW-1:0]` | in | LO frequency word, can change any time. f_LO = ftw * f_en / 2^PHW |
| `en` | in | High-rate output sample strobe, one `out_data` per pulse |
| `in_req` | out | High when the next `en` consumes `in_i` / `in_q` |
| `in_i`, `in_q` | in | Baseband sample (signed W bits), stable while `in_req` is high |
| `out_valid` | out | One pulse per `en`, ITER + 6 clocks later (the mixer is pipelined in four stages for 300 MHz) |
| `out_data[W-1:0]` | out | Real output, rounded and saturated |

## 4. How it works
Two `cic_interpolator` instances (I and Q) and a CORDIC-based `nco_dds` run from the same `en`. The CIC outputs are delayed to line up with the NCO, then two W x W multipliers (2 DSP slices) form I*cos - Q*sin. The result is rounded and saturated to W bits. With power-of-two R the CIC gain is 1, so a constant baseband (A, 0) gives a tone of amplitude A at the LO frequency.

## 5. Notes
- Full-scale I and Q together can exceed full scale (amplitude up to sqrt(2)): the output saturates. Keep I^2 + Q^2 below full scale, or back off one bit.
- The NCO spur level is set by ITER and the CORDIC; measure with an FFT of the output (`fft`) for your configuration.
- `ddc` followed by `duc` at the same LO frequency returns the baseband (with a factor 1/2 in the real-signal path, see the `ddc` guide).

## 6. Verification
`tb/tb_duc.v`, three configurations (W/N/R = 16/3/8, 16/4/16, 14/2/4):
- analytic: constant baseband (A, B) gives out = A*cos - B*sin of the reference NCO within 3 LSB (measured 0 LSB);
- bit-exact: random baseband with random gaps in `en`, compared with a reference built from verified `cic_interpolator` and `nco_dds` instances and the same rounding and saturation, including a run-time change of `ftw`.
Broken versions (wrong sign of the sine term, delay alignment off by one, no saturation) were confirmed to fail. Run: `python scripts/run_tests.py duc`.

## 7. Limitations
Fixed ratio and scaling per instance; LO phase offset fixed to 0; real output only.

## FPGA and ASIC target
Every module has a `TARGET` parameter (`"FPGA"` by default, or `"ASIC"`). It is passed down to sub-modules. For this core the logic is the same for both targets: the RTL is plain synchronous Verilog with no vendor primitives, no latches and no `initial` blocks. Run `python scripts/run_tests.py --target ASIC duc` to repeat the tests in ASIC mode.

<!-- perf:begin -->
## Performance

Measured with Vivado 2026.2, out-of-context, post-route, on xcau10p-ffvb676-2-e (Artix UltraScale+, speed grade -2), default parameters, 300 MHz constraint.

![Performance of duc](fig_performance.svg)

| LUT | FF | DSP | BRAM | WNS (ns) | Est. Fmax |
|---:|---:|---:|---:|---:|---:|
| 1376 | 1614 | 2 | 0 | +1.766 | 638 MHz |

Timing is **met** at 300 MHz. Numbers change with the parameters, the part and the tool version; re-run `vivado/synth_ooc.tcl` for your configuration.

### Simulated waveform

Taken from this core's own testbench (Icarus Verilog), busiest 36-clock window:

![Waveform of duc](fig_waveform.svg)

<!-- perf:end -->
