# interleaver (interleaver + conv_interleaver) - User Guide (basic edition)

## 1. Overview
Two blocks, both one symbol per clock:
- `interleaver`: row-column block interleaver / deinterleaver with a compile-time ROWS x COLS geometry, ping-pong buffered so there are no stalls in steady state.
- `conv_interleaver`: convolutional (Forney) interleaver / deinterleaver with compile-time B branches and delay increment M.

The **advanced edition** (commercial) adds run-time block geometry, LTE QPP and table-loaded permutations, and a run-time programmable convolutional interleaver.

## 2. interleaver
Parameters: `DW` (8), `ROWS` (8), `COLS` (16), `DEINT` (0 interleave, 1 deinterleave). Block length L = ROWS*COLS.
Ports: `clk`, `rst`, `idle`, `in_valid`, `in_data`, `in_ready`, `out_valid`, `out_data`, `out_first`, `out_last`.
Definition: interleaver output[j] = input[pi(j)] with pi(j) = row*COLS + col, j = col*ROWS + row (write rows, read columns). A DEINT = 1 instance with the same ROWS and COLS restores the original order exactly. Latency L + 1 clocks, output contiguous. `in_ready` falls only if both banks are full.
Memory: two banks of L words.

## 3. conv_interleaver
Parameters: `DW` (8), `B` (12), `M` (17), `DEINT`.
Ports: `clk`, `rst`, `in_valid`, `in_first` (forces branch 0, e.g. the MPEG sync byte), `in_data`, `out_valid`, `out_data`.
Branch i delays by i*M (interleaver) or (B-1-i)*M (deinterleaver) symbols; an interleaver followed by a deinterleaver has a constant delay of (B-1)*M*B. One RAM of M*B*(B-1)/2 words, latency 2 clocks. Output of the first symbols comes from the RAM's initial value (zero). Examples: B = 12, M = 17 for RS(204,188) outer interleaving.

## 4. Verification
`tb/tb_interleaver.v`: block geometries 4x3, 8x13 (with gaps), 32x32 and 2x1, interleaver-then-deinterleaver chain checked symbol by symbol against an independent permutation model, plus `out_first` / `out_last` and no input drops. Convolutional configurations (B, M) = (4,3), (12,17) with gaps and frame sync, (1,5), (7,0), (16,4) against a shift-register model and the chain delay. Deliberately broken versions of the address and length logic were confirmed to fail. Run: `python scripts/run_tests.py interleaver`.

## 5. Limitations
Fixed geometry per instance; row-column permutation only (block), no puncturing or bit-level interleaving.

## Counterparts under their own names
`rtl/deinterleaver.v` (block) and `rtl/conv_deinterleaver.v` (convolutional) are the receive-side modules: same parameters and ports as `interleaver` / `conv_interleaver` with the direction fixed to deinterleave (`DEINT = 1`), without the `DEINT` parameter. `tb/tb_deinterleaver.v` (run by `python scripts/run_tests.py interleaver`) chains interleaver -> deinterleaver (6 x 5, three blocks, random input bubbles; checks data, `out_first` and `out_last`) and conv_interleaver -> conv_deinterleaver (B = 4, M = 3, delay (B-1)*M*B = 36 symbols). Wrappers with the wrong direction were confirmed to fail.

## FPGA and ASIC target
`conv_interleaver` keeps its delay lines in a RAM. With `TARGET = "FPGA"` the RAM is initialised to zero, so the start-up fill (the first (B-1)*M*B output symbols) is deterministic zeros. With `TARGET = "ASIC"` there is no power-up value: that fill is undefined (X in simulation), and everything after it is exact. The testbench accepts X in the fill region in ASIC mode. The block interleaver has no such dependency. Memories are written as arrays: they infer block or distributed RAM in an FPGA flow. In an ASIC flow they become flip-flop arrays; for larger sizes replace them with the foundry's memory-compiler macros behind the same interface. The testbench passes in both modes. Run `python scripts/run_tests.py --target ASIC interleaver` to repeat the tests in ASIC mode.

<!-- perf:begin -->
## Performance

Measured with Vivado 2026.2, out-of-context, post-route, on xcau10p-ffvb676-2-e (Artix UltraScale+, speed grade -2), default parameters, 300 MHz constraint.

![Performance of interleaver](fig_performance.svg)

| LUT | FF | DSP | BRAM | WNS (ns) | Est. Fmax |
|---:|---:|---:|---:|---:|---:|
| 96 | 53 | 0 | 0 | +1.606 | 579 MHz |

Timing is **met** at 300 MHz. Numbers change with the parameters, the part and the tool version; re-run `vivado/synth_ooc.tcl` for your configuration.

### Simulated waveform

Taken from this core's own testbench (Icarus Verilog), busiest 36-clock window:

![Waveform of interleaver](fig_waveform.svg)

<!-- perf:end -->
