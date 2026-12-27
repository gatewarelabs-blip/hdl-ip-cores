# matmul - User Guide (basic edition)

## 1. Overview
N x N weight-stationary systolic array that multiplies INT8 matrices over AXI-Stream: `C = A * B`, with `B` of size
N x N and `A` of size M x N for any M >= 1. `B` is loaded once per packet and the rows of `A` stream through, one row
per clock. Results are exact signed 32-bit integers (no rounding, no saturation).

The **advanced edition** (commercial) adds run-time matrix sizes with tiling and run-time INT8 / BF16 / FP8 formats.

## 2. Parameters
| Name | Default | Meaning |
|---|---|---|
| TARGET | "FPGA" | "FPGA" or "ASIC" |
| N | 4 | Array size. Simulated at 2, 4 and 8 |

## 3. Ports
| Port | Dir | Width | Meaning |
|---|---|---|---|
| clk, rst | in | 1 | Clock, synchronous reset |
| s_axis_tdata | in | N*8 | N signed bytes, element 0 in bits [7:0] |
| s_axis_tvalid / tready | in / out | 1 | Handshake |
| s_axis_tlast | in | 1 | Last row of A |
| m_axis_tdata | out | N*32 | One row of C, element 0 in bits [31:0] |
| m_axis_tvalid / tready | out / in | 1 | Handshake |
| m_axis_tlast | out | 1 | Last row of C |

## 4. Protocol
1. N beats: the rows of B, row 0 first.
2. M beats: the rows of A, `tlast` on the last one. One row of C leaves for each.
3. The next packet starts with a new B. `s_axis_tready` stays low until the previous rows have left the array.

A `tlast` during the B rows discards the partial packet.

<!-- wave:begin -->
![simulated waveform](fig_waveform.svg)

The N rows of B and then the rows of A enter on `s_axis`; the rows of C leave on `m_axis`. Taken from the testbench.
<!-- wave:end -->

## 5. Measured behaviour (RTL simulation)
| N | First A row accepted to first C row, clocks (= 2N+2) | 100 A rows, no back-pressure |
|---|---|---|
| 2 | 6 | 100 rows in 100 clocks, no input stall |
| 4 | 10 | 100 rows in 100 clocks, no input stall |
| 8 | 18 | 100 rows in 100 clocks, no input stall |

FPGA resources and clock frequency: see the Performance section below.

## 6. Verification
`tb/tb_matmul.v`: 60 random packets (1 to 40 rows of A) with input gaps and output back-pressure, including an
all-(-128) packet, each output compared with an integer reference written in the testbench; then a full-rate packet.
Also run at N = 2 and N = 8. Run: `python scripts/run_tests.py matmul` (add `--target ASIC`).

## 7. Limitations
INT8 only. B is exactly N x N and A has exactly N columns: pad smaller matrices with zeros; larger ones must be split
and added by the host. No requantisation or activation function. No AXI4-Lite or DMA engine is included.

## FPGA and ASIC target
The logic is the same for both values of `TARGET`: plain synchronous Verilog, no vendor primitives, no latches, no
`initial` blocks. Both values were simulated. No ASIC synthesis has been run.

<!-- perf:begin -->
## Performance

Measured with Vivado 2026.2, out-of-context, post-route, on xcau10p-ffvb676-2-e (Artix UltraScale+, speed grade -2), default parameters, 300 MHz constraint.

![Performance of matmul](fig_performance.svg)

| LUT | FF | DSP | BRAM | WNS (ns) | Est. Fmax |
|---:|---:|---:|---:|---:|---:|
| 281 | 288 | 14 | 0 | +0.998 | 428 MHz |

Timing is **met** at 300 MHz. Numbers change with the parameters, the part and the tool version; re-run `vivado/synth_ooc.tcl` for your configuration.

### Simulated waveform

Taken from this core's own testbench (Icarus Verilog), busiest 36-clock window:

![Waveform of matmul](fig_waveform.svg)

<!-- perf:end -->
