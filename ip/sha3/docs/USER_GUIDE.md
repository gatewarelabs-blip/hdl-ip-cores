# sha3 - SHA-3 and SHAKE hash core

## 1. Overview

`sha3` computes the FIPS 202 hash functions: SHA3-224, SHA3-256, SHA3-384, SHA3-512, and the extendable-output
functions SHAKE128 and SHAKE256. The function is chosen at build time. It runs one Keccak round per clock.

The **advanced edition** adds run-time choice of function and output length, unlimited SHAKE output, a custom
padding byte (cSHAKE, KMAC, original Keccak) and more rounds per clock.

## 2. Parameters

| Parameter | Default | Meaning |
|---|---|---|
| `TARGET` | `"FPGA"` | `"FPGA"` or `"ASIC"`; the logic is the same, there are no memories |
| `ALG` | `"SHA3-256"` | `"SHA3-224"`, `"SHA3-256"`, `"SHA3-384"`, `"SHA3-512"`, `"SHAKE128"`, `"SHAKE256"` |
| `OUT_BYTES` | 32 | SHAKE only: output length in bytes (1 or more) |

## 3. Ports

| Port | Dir | Meaning |
|---|---|---|
| `clk`, `rst` | in | clock; synchronous reset, active high |
| `in_valid`, `in_ready` | in, out | input handshake |
| `in_data[63:0]` | in | message word, first byte in bits [7:0] |
| `in_last` | in | this is the final word of the message |
| `in_bytes[3:0]` | in | valid bytes in the final word, 0 to 8 (ignored otherwise) |
| `out_valid`, `out_ready` | out, in | output handshake |
| `out_data[63:0]` | out | digest word, first byte in bits [7:0] |
| `out_bytes[3:0]` | out | valid bytes in this word |
| `out_last` | out | final digest word |

## 4. Using it

1. Send the message as 64-bit words. Every word is full except the last, which has `in_last` = 1.
2. An empty message is one word with `in_last` = 1 and `in_bytes` = 0.
3. Read the digest until `out_last`. The core then accepts the next message.

All padding is done inside the core.

## 5. Throughput

Each block takes one clock per input word plus 24 clocks of permutation.

| Function | Block (bits) | Clocks per block | Gbit/s at 300 MHz |
|---|---:|---:|---:|
| SHA3-224 | 1152 | 42 | 8.2 |
| SHA3-256, SHAKE256 | 1088 | 41 | 8.0 |
| SHA3-384 | 832 | 37 | 6.7 |
| SHA3-512 | 576 | 33 | 5.2 |
| SHAKE128 | 1344 | 45 | 9.0 |

These are figures for long messages. A short message costs at least one whole block.

## 6. Verification

`python scripts/run_tests.py sha3` and `python scripts/run_tests.py --target ASIC sha3`. 72 messages over all six
functions, with lengths on both sides of every padding boundary, random input gaps and random back-pressure. The
expected digests come from Python's `hashlib`, an independent implementation. Regenerate them with
`python ip/sha3/tb/sha3_ref.py`.

## 7. Limitations

- One message at a time; no context save and restore.
- Whole bytes only (no bit-length messages).
- No side-channel countermeasures: do not use it on secret data where power or EM analysis matters.
- Not NIST (CAVP/CMVP) validated.
- Not yet tried on hardware.

<!-- perf:begin -->
## Performance

Measured with Vivado 2026.2, out-of-context, post-route, on xcau10p-ffvb676-2-e (Artix UltraScale+, speed grade -2), default parameters, 300 MHz constraint.

![Performance of sha3](fig_performance.svg)

| LUT | FF | DSP | BRAM | WNS (ns) | Est. Fmax |
|---:|---:|---:|---:|---:|---:|
| 4618 | 1649 | 0 | 0 | +0.563 | 361 MHz |

Timing is **met** at 300 MHz. Numbers change with the parameters, the part and the tool version; re-run `vivado/synth_ooc.tcl` for your configuration.

### Simulated waveform

Taken from this core's own testbench (Icarus Verilog), busiest 36-clock window:

![Waveform of sha3](fig_waveform.svg)

<!-- perf:end -->
