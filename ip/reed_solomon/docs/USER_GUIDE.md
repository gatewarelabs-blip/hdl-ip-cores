# reed_solomon (rs_encoder + rs_decoder) - User Guide (basic edition)

## 1. Overview
Systematic Reed-Solomon RS(NS, NS-2T) over GF(2^M). Both blocks process **one symbol per clock** and accept back-to-back blocks. All Galois-field constants are derived at elaboration; there are no tables. Shortened codes (NS < 2^M-1) are supported.

The **advanced edition** (commercial) takes the error capability t and the block length as run-time inputs on one hardware build.

## 2. Parameters (both blocks)
| Name | Default | Meaning |
|---|---|---|
| M | 8 | Symbol width |
| POLY | 285 | Field polynomial (0x11D for GF(256)) |
| T | 8 | Correctable symbol errors |
| NS | 204 | Block length in symbols (K = NS - 2T) |
| FCR | 0 | First consecutive root of the generator, g(x) = prod (x - alpha^(FCR+i)) |

## 3. rs_encoder ports
`clk`, `rst`, `in_valid`, `in_data[M-1:0]`, `in_ready` (low while the 2T parity symbols are shifted out), `out_valid`, `out_data`, `out_first`, `out_last`. Output is K data symbols followed by 2T parity symbols, contiguous, 1 clock latency.

## 4. rs_decoder ports
`clk`, `rst`, `in_valid`, `in_data`, `out_valid`, `out_data`, `out_first`, `out_last`, `out_nerr` (number of corrected symbols), `out_fail` (more than T errors, uncorrectable).
`out_nerr` and `out_fail` are valid with the last symbol of a block (`out_last`). The output is the corrected block (data and parity). A failed block is passed through uncorrected.

Latency of the decoder: NS + 3T + 7 clocks (measured).

## 5. Architecture
Syndrome unit (2T constant multipliers) while the block streams into a ring buffer, inversionless Berlekamp-Massey for the locator and evaluator, then Chien search plus Forney correction on the way out.

## 6. Verification
`tb/tb_reed_solomon.v`: four codes (RS(204,188), RS(255,239) with FCR = 1, RS(48,40) with FCR = 112, a GF(16) code), each with 0 to T+2 injected errors per block, random error positions and values, back-to-back blocks; error count and failure flag checked. Encoder parity also compared with an independent Python model. Run: `python scripts/run_tests.py reed_solomon`.

## 7. Limitations
No erasure decoding. When more than T errors occur the failure flag is raised for almost all, but not provably all, cases (inherent to bounded-distance decoding). Not checked against any standard's conformance vectors.

## FPGA and ASIC target
Every module has a `TARGET` parameter (`"FPGA"` by default, or `"ASIC"`). It is passed down to sub-modules. For this core the logic is the same for both targets: the RTL is plain synchronous Verilog with no vendor primitives, no latches and no `initial` blocks. The decoder's inverse table is constant logic (no `initial` block), so it is identical for both targets. Memories are written as arrays: they infer block or distributed RAM in an FPGA flow. In an ASIC flow they become flip-flop arrays; for larger sizes replace them with the foundry's memory-compiler macros behind the same interface. The testbench passes in both modes. Run `python scripts/run_tests.py --target ASIC reed_solomon` to repeat the tests in ASIC mode.

## Error rate (simulation)

RS(204,188), t = 8, BPSK with added white Gaussian noise and hard decisions. The Verilog encoder and decoder were simulated with random channel errors; no block with t or fewer errors was decoded wrongly. The lines are bounded-distance theory. These are simulation results, not measurements on hardware.

![Error rate of reed_solomon](fig_error_rate.svg)

| Eb/N0 dB | blocks | frame error rate (Verilog) | theory | wrong and not flagged |
|---:|---:|---:|---:|---:|
| 4.5 | 600 | 0.993 | 0.994 | 0 |
| 5 | 600 | 0.863 | 0.884 | 0 |
| 5.5 | 600 | 0.475 | 0.471 | 0 |
| 6 | 600 | 0.0883 | 0.0982 | 0 |

<!-- perf:begin -->
## Performance

Measured with Vivado 2026.2, out-of-context, post-route, on xcau10p-ffvb676-2-e (Artix UltraScale+, speed grade -2), default parameters, 300 MHz constraint.

![Performance of reed_solomon](fig_performance.svg)

| LUT | FF | DSP | BRAM | WNS (ns) | Est. Fmax |
|---:|---:|---:|---:|---:|---:|
| 1654 | 968 | 0 | 0.5 | +0.475 | 350 MHz |

Timing is **met** at 300 MHz. Numbers change with the parameters, the part and the tool version; re-run `vivado/synth_ooc.tcl` for your configuration.

### Simulated waveform

Taken from this core's own testbench (Icarus Verilog), busiest 36-clock window:

![Waveform of reed_solomon](fig_waveform.svg)

<!-- perf:end -->
