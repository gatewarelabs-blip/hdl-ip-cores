# ldpc (basic) - User Guide

## 1. Overview
LDPC **encoder** (`ldpc_encoder`) and soft-input **decoder** (`ldpc_decoder`) for one fixed quasi-cyclic code:
**(432, 216), rate 1/2**, Z = 54. The matrix is our own (21 circulants, no 4- or 6-cycles, dual-diagonal parity part, see `rtl/ldpc_code.v`);
it is **not** the code of any communication standard. Small and serial, one bit or edge per clock.

| | Encoder | Decoder |
|---|---|---|
| Work per block | 216 bits in, about 2400 clocks, 432 bits out | 432 LLRs in, about 2700 clocks per iteration, 216 bits out |
| At 300 MHz | about 21 Mbit/s of information | about 2 Mbit/s of information at 10 iterations |

(Rates computed from the simulated clock counts.)

## 2. Parameters
| Name | Default | Description |
|------|---------|-------------|
| `MAXIT` | 20 | Decoder iteration limit (1..255); stops earlier when all checks are satisfied |
| `TARGET` | "FPGA" | "FPGA" or "ASIC" (same logic, memories are inferred) |

## 3. Ports
| Port | Dir | Width | Description |
|------|-----|-------|-------------|
| `clk`, `rst` | in | 1 | Clock, synchronous reset |
| `in_valid`, `in_ready` | in, out | 1 | Input handshake |
| `in_data` (encoder) | in | 1 | Information bit |
| `in_llr` (decoder) | in | 6 | Signed LLR, **positive = bit 0**, in codeword order (information, then parity) |
| `out_valid`, `out_data`, `out_first`, `out_last` | out | 1 | Encoder: codeword. Decoder: decoded information bits |
| `out_ready` | in | 1 | Back-pressure: a bit is taken when `out_valid` and `out_ready` are both high. Tie to 1 if not needed |
| `stat_valid`, `stat_iter`, `stat_ok` | out (decoder) | 1, 8, 1 | After the data: iterations used; `stat_ok` = all parity checks satisfied |

The outputs hold their value while `out_ready` is low. One block at a time. `stat_valid` comes after the last bit has been taken.

## 4. Scaling the soft input
Quantise the channel LLR (for BPSK, 2y/sigma^2) so that typical values are around +-4 to +-8 and clip to +-31.
Use 0 for erased (punctured) bits.

## 5. Architecture
Layered min-sum with the check messages scaled by 3/4, 8-bit a-posteriori values, 6-bit messages; one edge per clock.
Every parity bit takes part in at least two checks. The encoder adds all four layers to get the first parity group, then solves the other three layer by layer.

## 6. Verification
`python scripts/run_tests.py ldpc` (and `--target ASIC`): 6 blocks at Eb/N0 from 0 to 8 dB. The encoder codeword and the
decoder's bits, iteration count and status are identical to the Python model (`tb/ldpc_ref.py`). This is a bit-exactness
check; error rates are measured separately below. The testbench also applies random `out_ready` stalls.

## 7. Notices
Some LDPC techniques and their use in particular standards may be covered by patents. Clearing them for your product is
your responsibility.

## Error rate (simulation)

BPSK with added white Gaussian noise, LLR = round(4 y) clipped to +-31, default parameters. Simulated with a software model whose decoded bits, iteration count and status were identical to the Verilog on 360 noisy blocks; the points use a C version of it, identical on 1,500 blocks. These are simulation results, not measurements on hardware.

![Error rate of ldpc](fig_error_rate.svg)

| Eb/N0 dB | blocks | frame errors | bit error rate | frame error rate | wrong but reported ok |
|---:|---:|---:|---:|---:|---:|
| 0.5 | 10,000 | 8,976 | 9.7e-02 | 9.0e-01 | 0 |
| 1 | 10,000 | 6,659 | 5.8e-02 | 6.7e-01 | 5 |
| 1.5 | 20,000 | 6,813 | 2.3e-02 | 3.4e-01 | 8 |
| 2 | 100,000 | 9,991 | 5.5e-03 | 1.0e-01 | 20 |
| 2.5 | 1,000,000 | 16,408 | 7.2e-04 | 1.6e-02 | 53 |
| 3 | 4,000,000 | 6,445 | 5.5e-05 | 1.6e-03 | 67 |
| 3.5 | 20,000,000 | 2,371 | 3.1e-06 | 1.2e-04 | 23 |
| 4 | 50,000,000 | 444 | 1.7e-07 | 8.9e-06 | 13 |
| 4.5 | 200,000,000 | 144 | 1.3e-08 | 7.2e-07 | 9 |
| 5 | 600,000,000 | 42 | 8.8e-10 | 7.0e-08 | 0 |

No error floor is visible down to the last point. Points with fewer than 100 frame errors are less precise. A wrong block can still pass all parity checks, rarely: add a CRC if that matters.

<!-- perf:begin -->
## Performance

Measured with Vivado 2026.2, out-of-context, post-route, on xcau10p-ffvb676-2-e (Artix UltraScale+, speed grade -2), default parameters, 300 MHz constraint.

![Performance of ldpc](fig_performance.svg)

| LUT | FF | DSP | BRAM | WNS (ns) | Est. Fmax |
|---:|---:|---:|---:|---:|---:|
| 274 | 94 | 0 | 1 | +0.276 | 327 MHz |

Timing is **met** at 300 MHz. Numbers change with the parameters, the part and the tool version; re-run `vivado/synth_ooc.tcl` for your configuration.

### Simulated waveform

Taken from this core's own testbench (Icarus Verilog), busiest 36-clock window:

![Waveform of ldpc](fig_waveform.svg)

<!-- perf:end -->

### Other modules of this core

Same part, tool and 300 MHz constraint.

| Module | LUT | FF | WNS (ns) | Est. Fmax |
|---|---:|---:|---:|---:|
| ldpc_encoder | 141 | 54 | +0.319 | 332 MHz |
