# nco_dds - User Guide

## 1. Overview
Numerically-controlled oscillator / direct digital synthesiser with quadrature outputs. A phase accumulator
feeds the pipelined CORDIC (`cordic_rot`), so no sine ROM and no multipliers are needed.

```
f_out = ftw / 2^PHW * f_clk          (enabled clocks only: f_clk -> the rate at which `en` is high)
resolution = f_clk / 2^PHW           (about 0.023 Hz at 100 MHz, PHW = 32)
```

## 2. Parameters
| Name | Default | Description |
|------|---------|-------------|
| `PHW` | 32 | Phase accumulator width |
| `W` | 16 | Output width (signed) |
| `PW` | 18 | Phase bits (accumulator MSBs) given to the CORDIC; `<= PHW`, sets the phase-truncation spur floor |
| `ITER` | 16 | CORDIC iterations (accuracy; `ITER >= W`) |

## 3. Ports
| Port | Dir | Width | Description |
|------|-----|-------|-------------|
| `clk`, `rst` | in | 1 | Clock, synchronous reset (accumulator -> 0) |
| `en` | in | 1 | Advance the oscillator / produce one sample |
| `ftw` | in | PHW | Frequency tuning word (can change every clock; takes effect on the next sample) |
| `poff` | in | PHW | Phase offset word (same scaling as `ftw`), added without altering frequency |
| `out_valid` | out | 1 | Sample valid, `ITER + 2` clocks after `en` |
| `cos_o`, `sin_o` | out | W signed | `A*cos(phi)`, `A*sin(phi)`, `A = 0.607 * K * (2^(W-1)-1) ~ 0.9996 * full scale` |

## 4. Usage notes
* **Tuning**: `ftw = round(f_out / f_clk * 2^PHW)`. For `f_clk = 100 MHz`, `f_out = 10 MHz`: `ftw = 32'h1999_999A`.
* **Frequency hopping / chirps**: write a new `ftw` every cycle; phase stays continuous (it is an accumulator).
* **Phase modulation (PSK)**: drive `poff` with the modulation word; frequency-modulation: modulate `ftw`.
* **Sample rate conversion**: `en` can be a lower-rate strobe, then `f_clk` in the formulas is the strobe rate.
* **Spurs**: phase truncation to `PW` bits and `W`-bit rounding set the noise floor. With `PW = W + 2` the spurs are
  limited by the output quantisation (about 6 dB/bit); increase `W`, `PW` and `ITER` together for better SFDR. Measured
  numbers are not claimed here - measure with an FFT of the output (`fft` core in this repository).
* The output amplitude is fixed; scale with a multiplier or CORDIC input if an amplitude control is needed
  (instantiate `cordic_rot` directly: `x_in = amplitude/K`).

## 5. Example: complex local oscillator at 21.4 MHz for a 100 MHz sampling rate
```verilog
nco_dds #(.PHW(32), .W(16), .PW(18)) u_lo (
    .clk(clk), .rst(rst), .en(1'b1),
    .ftw(32'h36C8_B439),           // 21.4/100 * 2^32
    .poff(32'd0),
    .out_valid(lo_v), .cos_o(lo_i), .sin_o(lo_q));
```
For a down-converter use `ddc`, which includes this NCO, the mixer and CIC decimators.

## 6. Verification
`tb/tb_nco_dds.v`: 6000 clocks with enable gaps, `ftw` changes at 2000 and 4000, and a phase-offset step; a
cycle-accurate model of the accumulator gives the phase for every output, compared with `cos`/`sin` from a
floating-point model: every sample within 4 LSB (max error printed by the test).

## 7. Limitations
No amplitude control, no dithering of the phase truncation, no sweep/ramp generator (drive `ftw` externally).

## FPGA and ASIC target
Every module has a `TARGET` parameter (`"FPGA"` by default, or `"ASIC"`). It is passed down to sub-modules. For this core the logic is the same for both targets: the RTL is plain synchronous Verilog with no vendor primitives, no latches and no `initial` blocks. Run `python scripts/run_tests.py --target ASIC nco_dds` to repeat the tests in ASIC mode.

<!-- perf:begin -->
## Performance

Measured with Vivado 2026.2, out-of-context, post-route, on xcau10p-ffvb676-2-e (Artix UltraScale+, speed grade -2), default parameters, 300 MHz constraint.

![Performance of nco_dds](fig_performance.svg)

| LUT | FF | DSP | BRAM | WNS (ns) | Est. Fmax |
|---:|---:|---:|---:|---:|---:|
| 932 | 948 | 0 | 0 | +1.986 | 742 MHz |

Timing is **met** at 300 MHz. Numbers change with the parameters, the part and the tool version; re-run `vivado/synth_ooc.tcl` for your configuration.

### Simulated waveform

Taken from this core's own testbench (Icarus Verilog), busiest 36-clock window:

![Waveform of nco_dds](fig_waveform.svg)

<!-- perf:end -->
