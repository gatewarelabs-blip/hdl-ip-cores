# bch (basic) - User Guide

## 1. Overview
Binary BCH **encoder** (`bch_encoder`) and **decoder** (`bch_decoder`) correcting **any 1 or 2 bit errors** per block,
bit serial. Default code BCH(63,51); other fields and shortened lengths by parameter (fixed at build time).

| | Encoder | Decoder |
|---|---|---|
| Rate | 1 bit / clock | 1 bit / clock in; about half that sustained |
| Latency | 1 clock | data output starts 5 clocks after the last input bit |
| Block | K data + 2M parity | the same |

## 2. Parameters (encoder and decoder must match)
| Name | Default | Description |
|------|---------|-------------|
| `M` | 6 | Field GF(2^M), 4 .. 12 |
| `POLY` | 'h43 | Primitive polynomial including x^M (default x^6+x+1) |
| `K` | 2^M-1-2M | Data bits per block; smaller values shorten the code |
| `TARGET` | "FPGA" | "FPGA" or "ASIC" (same logic) |

Some primitive polynomials: M=4 'h13, M=5 'h25, M=6 'h43, M=7 'h89, M=8 'h11D, M=9 'h211, M=10 'h409.
Only the default is exercised by the testbench.

## 3. Ports
| Port | Dir | Description |
|------|-----|-------------|
| `clk`, `rst` | in | Clock, synchronous reset |
| `in_valid`, `in_data`, `in_ready` | in, in, out | One bit per accepted clock |
| `out_valid`, `out_data`, `out_first`, `out_last` | out | Encoder: codeword (data then parity). Decoder: corrected data bits |
| `stat_valid`, `stat_nerr`, `stat_fail` | out (decoder) | After each block: errors found (parity included) and "uncorrectable detected" |

No output back-pressure.

## 4. Behaviour beyond the code's capability
With 3 or more errors a t = 2 code cannot correct the block. The decoder flags many such blocks (`stat_fail`) but not all:
some patterns look like a different codeword with 1 or 2 errors. Add a CRC if undetected errors matter.

## 5. Architecture
Encoder: LFSR with g(x) = m1(x) m3(x), computed at elaboration. Decoder: syndromes S1, S3; closed-form locator
S1 + S1^2 x + (S3 + S1^3) x^2 (no inversion, no Berlekamp-Massey); Chien search while the buffered data is read out.

## 6. Verification
`python scripts/run_tests.py bch` (and `--target ASIC`): 120 random blocks of BCH(63,51); codewords checked against a
bit-level polynomial division, then 0, 1, 2 or 3 errors injected. All blocks with up to 2 errors are corrected; of the 30
three-error blocks 11 were flagged and 19 were beyond what the code can detect.

## 7. Notices
This code is long established; still, some forward error correction schemes and their use in particular standards may be
covered by patents. Clearing them for your product is your responsibility.

## Error rate (simulation)

BCH(63,51), t = 2, BPSK with added white Gaussian noise and hard decisions. The Verilog encoder and decoder were simulated with random channel errors; no block with t or fewer errors was decoded wrongly. The lines are bounded-distance theory. These are simulation results, not measurements on hardware.

![Error rate of bch](fig_error_rate.svg)

| Eb/N0 dB | blocks | frame error rate (Verilog) | theory | wrong and not flagged |
|---:|---:|---:|---:|---:|
| 3 | 4,000 | 0.394 | 0.399 | 740 |
| 4 | 4,000 | 0.161 | 0.159 | 301 |
| 5 | 4,000 | 0.0365 | 0.0389 | 62 |
| 6 | 4,000 | 0.007 | 0.00533 | 14 |

**Warning:** of 2,394 blocks with more than 2 errors, 1,117 (47%) came out wrong **without** `stat_fail`. If wrong data matters in your design, add a CRC over the data (see `crc_gen`).

<!-- perf:begin -->
## Performance

Measured with Vivado 2026.2, out-of-context, post-route, on xcau10p-ffvb676-2-e (Artix UltraScale+, speed grade -2), default parameters, 300 MHz constraint.

![Performance of bch](fig_performance.svg)

| LUT | FF | DSP | BRAM | WNS (ns) | Est. Fmax |
|---:|---:|---:|---:|---:|---:|
| 71 | 63 | 0 | 0 | +1.928 | 712 MHz |

Timing is **met** at 300 MHz. Numbers change with the parameters, the part and the tool version; re-run `vivado/synth_ooc.tcl` for your configuration.

### Simulated waveform

Taken from this core's own testbench (Icarus Verilog), busiest 36-clock window:

![Waveform of bch](fig_waveform.svg)

<!-- perf:end -->

### Other modules of this core

Same part, tool and 300 MHz constraint.

| Module | LUT | FF | WNS (ns) | Est. Fmax |
|---|---:|---:|---:|---:|
| bch_encoder | 16 | 22 | +2.336 | >800 MHz |
