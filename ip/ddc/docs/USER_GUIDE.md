# ddc - User Guide (basic edition)

## 1. Overview
Digital down-converter: a real input is mixed with a quadrature NCO and filtered and decimated by two CIC decimators, giving complex baseband I/Q. Built from `nco_dds` (CORDIC based, no ROM) and `cic_decimator`.

The **advanced edition** (commercial) adds run-time decimation ratio and scaling and a LO phase offset input.

## 2. Parameters
| Name | Default | Meaning |
|---|---|---|
| W | 16 | Data width |
| PHW | 32 | NCO phase accumulator width |
| ITER | 16 | CORDIC iterations (NCO accuracy) |
| CIC_N | 4 | CIC stages |
| CIC_R | 16 | Decimation ratio (a power of two gives unity gain) |

## 3. Ports
`clk`, `rst`, `ftw[PHW-1:0]` (LO frequency word, may change any time), `in_valid` (ADC strobe), `in_data[W-1:0]`, `out_valid` (one pulse per CIC_R inputs), `out_i`, `out_q`.

LO frequency = ftw / 2^PHW * fs.

## 4. Behaviour
A full-scale tone at the LO frequency gives I = A/2 and Q = 0 (the other half sits at -2f). A tone offset from the LO rotates I/Q at the offset frequency. Follow with `fir_filter` to compensate CIC droop.

## 5. Verification
`tb/tb_ddc.v`: a real tone is down-converted and its measured magnitude and phase rotation are compared with theory (within about 1 percent). Run: `python scripts/run_tests.py ddc`.

## 6. Limitations
Fixed ratio and scaling; no LO phase input; truncating CIC output.

## Counterpart
Counterpart: `duc` is the transmit-side up-converter (CIC interpolation + NCO mixer).

## FPGA and ASIC target
Every module has a `TARGET` parameter (`"FPGA"` by default, or `"ASIC"`). It is passed down to sub-modules. For this core the logic is the same for both targets: the RTL is plain synchronous Verilog with no vendor primitives, no latches and no `initial` blocks. Run `python scripts/run_tests.py --target ASIC ddc` to repeat the tests in ASIC mode.

<!-- perf:begin -->
## Performance

Measured with Vivado 2026.2, out-of-context, post-route, on xcau10p-ffvb676-2-e (Artix UltraScale+, speed grade -2), default parameters, 300 MHz constraint.

![Performance of ddc](fig_performance.svg)

| LUT | FF | DSP | BRAM | WNS (ns) | Est. Fmax |
|---:|---:|---:|---:|---:|---:|
| 1428 | 1800 | 2 | 0 | +0.877 | 407 MHz |

Timing is **met** at 300 MHz. Numbers change with the parameters, the part and the tool version; re-run `vivado/synth_ooc.tcl` for your configuration.

### Simulated waveform

Taken from this core's own testbench (Icarus Verilog), busiest 36-clock window:

![Waveform of ddc](fig_waveform.svg)

<!-- perf:end -->
