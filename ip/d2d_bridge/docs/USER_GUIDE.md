# d2d_bridge (basic) - User Guide

## 1. Overview
An **AXI4-Lite chip-to-chip bridge** over a parallel source-synchronous link with CRC-32. Put one instance on each
chip and cross-connect the link pins. Each instance takes accesses for the other chip on `s_axil` and carries out the
other chip's accesses on `m_axil`, so both sides can be masters. The protocol is this library's own.

**Not included:** bursts, retry, flow control for more than one access, run-time link width, error statistics beyond
two counters (all of these are in the advanced edition), and any pin calibration or deskew. No hardware testing has
been done.

## 2. Parameters
| Name | Default | Description |
|------|---------|-------------|
| `TARGET` | `"FPGA"` | `"FPGA"` forwards the clock with an AMD `ODDRE1`; `"ASIC"` uses an inverter, to be replaced by the library's clock output cell |
| `LANES` | 16 | Data wires in each direction: 8, 16 or 32. Both ends must match |
| `AW` | 32 | Address width, up to 32 |
| `TIMEOUT` | 1024 | `clk` cycles before an unanswered access ends with SLVERR. Must exceed the round trip including the remote slave; keep it at least 64 |

## 3. Ports
| Group | Signals |
|---|---|
| Clock, reset | `clk`, `aresetn` (active low; release it synchronously to `clk`) |
| Local master | `s_axil_*` (AXI4-Lite slave; no `prot`) |
| Local slaves | `m_axil_*` (AXI4-Lite master; no `prot`) |
| Link out | `link_tx_clk`, `link_tx_data[LANES-1:0]`, `link_tx_frame` |
| Link in | `rclk` (the other chip's `link_tx_clk`), `link_rx_data`, `link_rx_frame` |
| Status | `stat_crc_errors`, `stat_timeouts` (16-bit, saturating, cleared by reset) |

The two chips' `clk` frequencies are independent.

## 4. Behaviour
* A write is accepted when `awvalid` and `wvalid` are both high. One write and one read may be in flight.
* A frame with a wrong CRC is discarded. There is **no retry**: the access ends with SLVERR after `TIMEOUT`.
* **A write that ends with SLVERR may or may not have happened** on the other chip (the request or the response can
  be the lost frame). A master that needs certainty must read back.
* The other chip's `bresp` and `rresp` are passed on unchanged.

## 5. Link protocol
A frame is a run of clocks with `link_*_frame` high, carrying 32-bit words, most significant part first:
header `{type[3:0], tag[3:0], strb[3:0], resp[1:0], 18'b0}`, then address and data for a write request (type 1),
address for a read request (type 2), nothing for a write response (type 3), data for a read response (type 4), and
last the CRC-32 (polynomial `04C11DB7`, initial value all ones, not reflected) over the words before it. Data changes
with the rising edge of `clk`; the forwarded clock rises in the middle of the word.

## 6. Timing constraints and board notes
Constrain `rclk` as a clock at the link frequency with input delays for `link_rx_*`, and treat `clk` and `rclk` as
asynchronous (`set_clock_groups -asynchronous`, preferably with `set_max_delay -datapath_only` on the crossing
registers). No input-delay values are supplied: they depend on the board or package.

## 7. Verification
`python scripts/run_tests.py d2d_bridge` (add `--target ASIC` for ASIC mode).

* `tb/tb_d2d_bridge.v`: two bridges on clocks of different frequency through `tb/d2d_link_model.v`. Clean traffic,
  random bit errors, lost words and flipped frame flags, a cut cable, and clocks 200 ppm apart. Every written value
  is unique and read back: no access returned wrong data with OKAY, every access ended, and with no errors injected
  every access was OKAY.
* `tb/tb_d2d_perf.v`: the figures below.

<!-- sim-perf:begin -->
## Simulated performance

Icarus Verilog, both chips at 300 MHz, 1.7 ns link delay, slaves that never stall. Clocks from the accepted request
to the response. These cycle counts are from simulation only; for place-and-route timing see the Performance section below.

| `LANES` | Write | Read |
|---:|---:|---:|
| 32 | 21 | 21 |
| 16 | 27 | 27 |
| 8 | 39 | 39 |
<!-- sim-perf:end -->

<!-- wave:begin -->
## Simulated waveform

![Waveform of d2d_bridge](fig_waveform.svg)

One write from the local master (`s_axil_awvalid`) leaves as a request frame on 16 lanes, and the response frame returns before `s_axil_bvalid` (the two chips run on unrelated clocks).
<!-- wave:end -->

<!-- perf:begin -->
## Performance

Measured with Vivado 2026.2, out-of-context, post-route, on xcau10p-ffvb676-2-e (Artix UltraScale+, speed grade -2), default parameters, 300 MHz constraint.

![Performance of d2d_bridge](fig_performance.svg)

| LUT | FF | DSP | BRAM | WNS (ns) | Est. Fmax |
|---:|---:|---:|---:|---:|---:|
| 438 | 887 | 0 | 0 | +0.606 | 367 MHz |

Timing is **met** at 300 MHz. Numbers change with the parameters, the part and the tool version; re-run `vivado/synth_ooc.tcl` for your configuration.

### Simulated waveform

Taken from this core's own testbench (Icarus Verilog), busiest 36-clock window:

![Waveform of d2d_bridge](fig_waveform.svg)

<!-- perf:end -->
