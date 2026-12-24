# fir_filter - User Guide (basic edition)

## 1. Overview
N-tap FIR filter in transposed form with constant coefficients. Every tap is one multiplier, one adder and one register, which maps to a single DSP slice per tap and keeps the input fan-out the only wide net. Full-precision accumulation, then scaling with round-half-up and saturation.

The **advanced edition** (commercial) adds run-time coefficient reload and run-time output scaling.

## 2. Parameters
| Name | Default | Meaning |
|---|---|---|
| N | 8 | Taps |
| W | 16 | Input width (signed) |
| CW | 16 | Coefficient width (signed) |
| OUT_W | 16 | Output width |
| SHIFT | 15 | Output = accumulator / 2^SHIFT |
| COEFFS | all zero | Packed coefficients, tap i at `COEFFS[i*CW +: CW]`. Tap 0 multiplies the newest sample |

Accumulator width = W + CW + ceil(log2 N).

## 3. Ports
`clk`, `rst`, `in_valid` (clock enable), `in_data[W-1:0]`, `out_valid` (one clock after `in_valid`), `out_data[OUT_W-1:0]`.

## 4. Usage
Choose coefficients scaled so that unity gain equals 2^SHIFT (Q1.15: SHIFT = 15). Symmetric coefficient sets are not folded in the basic edition. Constant coefficients let the synthesis tool simplify the multipliers (zeros, powers of two).

## 5. Verification
`tb/tb_fir_filter.v`: 9-tap symmetric filter, 3000 random samples with valid gaps, and full-scale bursts to exercise saturation, compared bit-exactly with an integer reference model. Run: `python scripts/run_tests.py fir_filter`.

## 6. Limitations
Coefficients are fixed at build time; no symmetry folding or decimation; one sample per clock. Synthesis results are not yet published.
