# fpu - floating-point add, subtract and multiply (FP32 or BF16)

## 1. Overview

`fpu` adds, subtracts and multiplies floating-point numbers. The format, FP32 (IEEE binary32) or BF16
(bfloat16), is chosen at build time. It accepts one operation per clock with a fixed latency.

The **advanced edition** adds run-time choice of FP32, BF16 and FP8 (E4M3, E5M2) for each operand and result,
all five rounding modes, and an exact dot product with a single rounding.

## 2. Parameters

| Parameter | Default | Meaning |
|---|---|---|
| `TARGET` | `"FPGA"` | `"FPGA"` or `"ASIC"`; the logic is the same, there are no memories |
| `FORMAT` | `"FP32"` | `"FP32"` or `"BF16"` |
| `W` | 32 or 16 | derived from `FORMAT`; do not override |

## 3. Ports

| Port | Dir | Meaning |
|---|---|---|
| `clk`, `rst` | in | clock; synchronous reset, active high |
| `in_valid`, `in_ready` | in, out | input handshake |
| `in_op[1:0]` | in | 0 `a+b`, 1 `a-b`, 2 `a*b` (3 is reserved and behaves as add) |
| `in_a[W-1:0]`, `in_b[W-1:0]` | in | operands |
| `out_valid`, `out_ready` | out, in | output handshake |
| `out_y[W-1:0]` | out | result |
| `out_flags[3:0]` | out | `{invalid, overflow, underflow, inexact}` for this result |

## 4. Timing

The result appears 8 clocks after the operands are accepted. Results come out in order. While `out_valid` is high
and `out_ready` is low the whole pipeline holds and `in_ready` is low. Peak rate is one operation per clock.

## 5. Arithmetic behaviour

- **Rounding:** round to nearest, ties to even, only. The exact result is rounded once.
- **Subnormals:** supported on inputs and outputs. Nothing is flushed to zero.
- **NaN:** every NaN result is the canonical quiet NaN, `0x7FC00000` (FP32) or `0x7FC0` (BF16). Input payloads and
  signs are not propagated. A signalling NaN input (mantissa MSB 0) sets `invalid`.
- **Invalid operations:** `inf - inf` (also `inf + -inf`) and `0 * inf` give the canonical NaN and set `invalid`.
- **Infinities:** otherwise follow IEEE 754.
- **Zero sign:** an exact zero from adding opposite values is `+0`; `-0 + -0` is `-0`; a product takes the XOR of
  the signs.
- **Overflow:** a rounded result above the largest finite number becomes infinity; sets `overflow` and `inexact`.
- **Underflow:** set when the exact (unrounded) result is non-zero, smaller in magnitude than the smallest normal
  number, **and** the delivered result is inexact. Tininess is detected *before* rounding. (RISC-V detects it after
  rounding, so this flag differs for results that round up to the smallest normal number.)
- **Flags** are per result; keep your own sticky register if you need one.

## 6. Verification

`python scripts/run_tests.py fpu` and `python scripts/run_tests.py --target ASIC fpu`. For each format, 3434
operations: every pair of 22 special values (484 pairs), each pair of those with all three operations for part of
the set, and random operands including near-cancellation, subnormals, values near overflow and tie cases, with
random input gaps and back-pressure. Expected results come from `tb/fpu_ref.py`, which computes with exact rational
arithmetic; for FP32 it is also checked against the host's IEEE double arithmetic. Regenerate with
`python ip/fpu/tb/fpu_ref.py` (`--seed`, `--scale` for other or longer runs). At release, two further seeds with `--scale 8` passed (87,744
results over both formats).

**Not covered:** the input space is far too large to test exhaustively; no formal proof; no comparison with
Berkeley TestFloat or SoftFloat; flags are checked against this project's model only.

With `FORMAT` = "BF16" the same flow gives 426 LUT, 311 FF, no DSP, WNS +1.046 ns at 300 MHz (the FP32 figures
are under Performance).

## 7. Limitations

- No divide, square root, fused multiply-add, compare or integer conversion.
- One rounding mode.
- Not IEEE 754 certified.
- Not yet tried on hardware.

<!-- perf:begin -->
## Performance

Measured with Vivado 2026.2, out-of-context, post-route, on xcau10p-ffvb676-2-e (Artix UltraScale+, speed grade -2), default parameters, 300 MHz constraint.

![Performance of fpu](fig_performance.svg)

| LUT | FF | DSP | BRAM | WNS (ns) | Est. Fmax |
|---:|---:|---:|---:|---:|---:|
| 734 | 506 | 2 | 0 | +0.647 | 372 MHz |

Timing is **met** at 300 MHz. Numbers change with the parameters, the part and the tool version; re-run `vivado/synth_ooc.tcl` for your configuration.

### Simulated waveform

Taken from this core's own testbench (Icarus Verilog), busiest 36-clock window:

![Waveform of fpu](fig_waveform.svg)

<!-- perf:end -->
