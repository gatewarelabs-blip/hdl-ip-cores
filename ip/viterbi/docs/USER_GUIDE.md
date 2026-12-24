# viterbi (conv_encoder + viterbi_decoder) - User Guide (basic edition)

## 1. Overview
Rate-1/2 convolutional encoder and a fully parallel soft- or hard-decision Viterbi decoder. The decoder has 2^(K-1) add-compare-select units and decodes **one bit per clock** with no external memory. Survivors use register exchange, so latency is constant and low. Defaults are the widely used K = 7, (171, 133) octal code.

The **advanced edition** (commercial) takes generators, inversion, constraint length and decision delay as run-time inputs.

## 2. conv_encoder
Parameters: `K` (7), `G0` (121 = 8'o171), `G1` (91 = 8'o133), `OUT_INV` (bit i inverts coded output i; CCSDS uses 2'b10).
Ports: `clk`, `rst`, `in_valid`, `in_bit`, `out_valid`, `c0`, `c1`. Output is registered. The register starts at zero; terminate a block with K-1 zero bits.

## 3. viterbi_decoder
| Parameter | Default | Meaning |
|---|---|---|
| K, G0, G1, OUT_INV | 7, 121, 91, 0 | Must match the encoder |
| SW | 3 | Soft-input width. 0 = most reliable 0, 2^SW-1 = most reliable 1. SW = 1 is hard decision |
| DEPTH | 64 | Decision delay; use at least 5K for rate 1/2 and 8K for punctured codes |

Ports: `clk`, `rst`, `in_valid`, `in_s0`, `in_s1` (soft values of code bits 0 and 1), `in_e0`, `in_e1` (erasure flags), `out_valid`, `out_bit`.

## 4. Behaviour
- Decoded bit n appears DEPTH-1 valid symbols after code symbol n. To flush the last bits of a block, send at least DEPTH-1 further symbols (tail bits and erasures).
- **Puncturing**: depuncture by inserting symbols with the erasure flag set where bits were removed (2/3, 3/4, 5/6, 7/8).
- Path metrics use modulo normalisation, so no rescaling logic is needed.
- The initial state is assumed to be zero.

## 5. Verification
`tb/tb_viterbi.v`: noise-free decoding at rate 1/2 and punctured 3/4 is error-free. Noisy runs at Eb/N0 = 3 dB (rate 1/2) and 5 dB (rate 3/4) must stay below 3e-3 BER and far below the uncoded error rate. Run: `python scripts/run_tests.py viterbi`.

## 6. Limitations
Fixed code per instance, rate 1/2 mother code only. Register exchange costs 2^(K-1) x DEPTH flip-flops, which grows quickly with K (a traceback design would be smaller for large K). Not tested against any standard's conformance vectors. Synthesis results are not yet published.
