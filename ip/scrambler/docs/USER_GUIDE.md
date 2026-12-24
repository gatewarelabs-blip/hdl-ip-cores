# scrambler - User Guide (basic edition)

## 1. Overview
LFSR scrambler, descrambler and PRBS generator processing DW bits per clock, with a compile-time polynomial. Supports additive (synchronous) and multiplicative (self-synchronising) operation.

The **advanced edition** (commercial) takes the polynomial, seed, mode and bit order as run-time inputs and adds a bypass mode.

## 2. Parameters
| Name | Default | Meaning |
|---|---|---|
| DW | 8 | Bits per clock |
| LMAX | 7 | LFSR length in bits |
| TAPS | 7'h48 | Tap mask: u[n] = XOR of u[n-1-k] for each set bit k |
| SEED | 7'h7F | Initial state, loaded at reset and when `sync` is high |
| MODE | 0 | 0 additive, 1 multiplicative scrambler, 2 multiplicative descrambler |
| MSB_FIRST | 0 | 1 = bit DW-1 is first in time |

A polynomial term x^(d-j) means tap bit j-1. Examples: 802.11 x^7+x^4+1 -> LMAX 7, TAPS 7'h48. x^15+x^14+1 -> 15'h4001 ... PRBS31 x^31+x^28+1 -> 31'h40000004. V.34 x^23+x^18+1 (multiplicative) -> 23'h420000.

## 3. Ports
`clk`, `rst`, `sync` (with `in_valid`: reload SEED before this word), `in_valid`, `in_data`, `out_valid`, `out_data` (registered, 1 clock latency).

## 4. Usage
- **Additive**: the same operation scrambles and descrambles. Use identical TAPS and SEED on both sides and pulse `sync` with the first word of each frame.
- **Multiplicative**: the descrambler recovers after LMAX bits whatever its initial state.
- **PRBS**: MODE 0 with zero input; the 802.11 PRBS7 sequence has period 127.

## 5. Verification
`tb/tb_scrambler.v`: seven configurations (various widths, polynomials, bit orders, valid gaps, sync) against an independent bit-serial model; PRBS7 start pattern, period 127 and 64 ones; additive round trip; multiplicative round trip with a wrong descrambler seed. Run: `python scripts/run_tests.py scrambler`.

## 6. Limitations
Fixed polynomial per instance; LMAX >= 1.

## 7. descrambler (counterpart)
`rtl/descrambler.v` is the receive-side counterpart under its own name: `descrambler` has the same parameters as `scrambler` except `MULTIPLICATIVE` replaces `MODE` (1 = self-synchronising descrambler, scrambler MODE 1 on the transmit side; 0 = additive, same TAPS / SEED as the transmitter and `sync` with the first word). Ports are identical. `tb/tb_descrambler.v` (run by `python scripts/run_tests.py scrambler`) round-trips additive and multiplicative streams with random valid gaps; the multiplicative descrambler starts from a deliberately wrong seed and must recover. Breaking the wrapper's mode selection makes it fail.

## FPGA and ASIC target
Every module has a `TARGET` parameter (`"FPGA"` by default, or `"ASIC"`). It is passed down to sub-modules. For this core the logic is the same for both targets: the RTL is plain synchronous Verilog with no vendor primitives, no latches and no `initial` blocks. Run `python scripts/run_tests.py --target ASIC scrambler` to repeat the tests in ASIC mode.

<!-- perf:begin -->
## Performance

Measured with Vivado 2026.2, out-of-context, post-route, on xcau10p-ffvb676-2-e (Artix UltraScale+, speed grade -2), default parameters, 300 MHz constraint.

![Performance of scrambler](fig_performance.svg)

| LUT | FF | DSP | BRAM | WNS (ns) | Est. Fmax |
|---:|---:|---:|---:|---:|---:|
| 12 | 16 | 0 | 0 | +2.703 | >800 MHz |

Timing is **met** at 300 MHz. Numbers change with the parameters, the part and the tool version; re-run `vivado/synth_ooc.tcl` for your configuration.

### Simulated waveform

Taken from this core's own testbench (Icarus Verilog), busiest 36-clock window:

![Waveform of scrambler](fig_waveform.svg)

<!-- perf:end -->
