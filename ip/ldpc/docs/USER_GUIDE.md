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
| `stat_valid`, `stat_iter`, `stat_ok` | out (decoder) | 1, 8, 1 | After the data: iterations used; `stat_ok` = all parity checks satisfied |

No output back-pressure. One block at a time.

## 4. Scaling the soft input
Quantise the channel LLR (for BPSK, 2y/sigma^2) so that typical values are around +-4 to +-8 and clip to +-31.
Use 0 for erased (punctured) bits.

## 5. Architecture
Layered min-sum with the check messages scaled by 3/4, 8-bit a-posteriori values, 6-bit messages; one edge per clock.
Every parity bit takes part in at least two checks. The encoder adds all four layers to get the first parity group, then solves the other three layer by layer.

## 6. Verification
`python scripts/run_tests.py ldpc` (and `--target ASIC`): 6 blocks at Eb/N0 from 0 to 8 dB. The encoder codeword and the
decoder's bits, iteration count and status are identical to the Python model (`tb/ldpc_ref.py`). This is a bit-exactness
check, not a measurement of the code's error rate: no BER curves have been run.

## 7. Notices
Some LDPC techniques and their use in particular standards may be covered by patents. Clearing them for your product is
your responsibility.

## Error rate (simulation)

BPSK with added white Gaussian noise, LLR = round(4 y) clipped to +-31, default parameters. Simulated with a software model whose decoded bits, iteration count and status were identical to the Verilog on 360 noisy blocks. These are simulation results, not measurements on hardware.

![Error rate of ldpc](fig_error_rate.svg)

| Eb/N0 dB | blocks | bit error rate | frame error rate | wrong but reported ok |
|---:|---:|---:|---:|---:|
| 0.5 | 500 | 9.5e-02 | 8.9e-01 | 0 |
| 1 | 500 | 5.5e-02 | 6.5e-01 | 0 |
| 1.5 | 500 | 2.6e-02 | 3.8e-01 | 0 |
| 2 | 1,000 | 6.4e-03 | 1.2e-01 | 0 |
| 2.5 | 5,000 | 7.6e-04 | 2.1e-02 | 0 |
| 3 | 44,000 | 7.0e-05 | 2.3e-03 | 1 |
| 3.5 | 200,000 | 4.2e-06 | 1.8e-04 | 0 |
| 4 | 200,000 | 5.1e-07 | 3.0e-05 | 0 |

Points above 3 dB rest on fewer than 100 frame errors. A wrong block can still pass all parity checks, rarely: add a CRC if that matters.

<!-- perf:begin -->
## Performance

Measured with Vivado 2026.2, out-of-context, post-route, on xcau10p-ffvb676-2-e (Artix UltraScale+, speed grade -2), default parameters, 300 MHz constraint.

![Performance of ldpc](fig_performance.svg)

| LUT | FF | DSP | BRAM | WNS (ns) | Est. Fmax |
|---:|---:|---:|---:|---:|---:|
| 276 | 94 | 0 | 1 | +0.174 | 317 MHz |

Timing is **met** at 300 MHz. Numbers change with the parameters, the part and the tool version; re-run `vivado/synth_ooc.tcl` for your configuration.

### Simulated waveform

Taken from this core's own testbench (Icarus Verilog), busiest 36-clock window:

![Waveform of ldpc](fig_waveform.svg)

<!-- perf:end -->

### Other modules of this core

Same part, tool and 300 MHz constraint.

| Module | LUT | FF | WNS (ns) | Est. Fmax |
|---|---:|---:|---:|---:|
| ldpc_encoder | 127 | 54 | +0.715 | 382 MHz |
