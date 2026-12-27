# aes (basic) - User Guide

## 1. Overview
AES-128 (FIPS 197) block **encryption** (`aes_encrypt`) and **decryption** (`aes_decrypt`), iterative, one round per clock.
Single 128-bit block interface (this is the raw block cipher: ECB). No modes of operation and no 192/256-bit keys in this edition.

| | aes_encrypt | aes_decrypt |
|---|---|---|
| Key load | 1 clock (schedule computed on the fly) | 11 clocks (round keys stored) |
| Latency | 10 clocks | 10 clocks |
| Throughput | 1 block / 11 clocks | 1 block / 11 clocks |

At 300 MHz that is 3.49 Gbit/s; see Performance for the clock speed actually measured.

## 2. Parameters
| Name | Default | Description |
|------|---------|-------------|
| `TARGET` | "FPGA" | "FPGA" or "ASIC". The logic is the same: S-boxes are plain case tables, round keys are an inferred register file |

## 3. Ports (both modules)
| Port | Dir | Width | Description |
|------|-----|-------|-------------|
| `clk`, `rst` | in | 1 | Clock, synchronous reset |
| `key_valid`, `key` | in | 1, 128 | Load a key (accepted when `key_ready`) |
| `key_ready` | out | 1 | High when a key may be loaded |
| `s_valid`, `s_data` | in | 1, 128 | Input block |
| `s_ready` | out | 1 | Block accepted when `s_valid & s_ready` |
| `m_valid`, `m_data` | out | 1, 128 | Result, held until `m_ready` |
| `m_ready` | in | 1 | Consumer ready |

Byte order is that of FIPS 197: `s_data[127:120]` is the first byte of the block, `key[127:120]` the first byte of the key.

## 4. Using it
1. Pulse `key_valid` with the key.
2. Present blocks on `s_data`; the key is reused until you load another.

## 5. Verification
`python scripts/run_tests.py aes` (and `--target ASIC`): 40 blocks through each direction with random input gaps and output
back-pressure, including the FIPS 197 appendix B and C.1 examples. The other expected values come from an independent Python
model (`tb/aes_ref.py`) that is itself checked against the FIPS 197 examples.

## 6. Limits and notices
* **Not hardened against side-channel attacks** (power, EM, timing of surrounding logic, fault injection).
* A block cipher alone is not a secure protocol: use an appropriate mode and authentication.
* Not FIPS 140 validated.
* **Encryption hardware and source code may be subject to export-control and import rules** in your country. Check them before you ship.

<!-- perf:begin -->
## Performance

Measured with Vivado 2026.2, out-of-context, post-route, on xcau10p-ffvb676-2-e (Artix UltraScale+, speed grade -2), default parameters, 300 MHz constraint.

![Performance of aes](fig_performance.svg)

| LUT | FF | DSP | BRAM | WNS (ns) | Est. Fmax |
|---:|---:|---:|---:|---:|---:|
| 1280 | 2580 | 0 | 6 | +0.488 | 351 MHz |

Timing is **met** at 300 MHz. Numbers change with the parameters, the part and the tool version; re-run `vivado/synth_ooc.tcl` for your configuration.

### Simulated waveform

Taken from this core's own testbench (Icarus Verilog), busiest 36-clock window:

![Waveform of aes](fig_waveform.svg)

<!-- perf:end -->

### Other modules of this core

Same part, tool and 300 MHz constraint.

| Module | LUT | FF | WNS (ns) | Est. Fmax |
|---|---:|---:|---:|---:|
| aes_encrypt | 571 | 399 | +0.432 | 345 MHz |
