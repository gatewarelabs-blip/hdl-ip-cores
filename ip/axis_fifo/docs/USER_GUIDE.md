# axis_fifo - User Guide

## 1. Overview
AXI4-Stream FIFO with `tdata`, `tlast` and `tuser`, full throughput (one beat per clock in steady state) and
registered master-side outputs. Storage is the BRAM-friendly `sync_fifo`; a two-entry output stage (register +
skid) hides the RAM read latency.

## 2. Block diagram
```
 s_axis --> [sync_fifo RAM, 2^AW] --> [read pipeline: 1 clk] --> [out reg][skid reg] --> m_axis
     tready = ~full                         rd_en = ~empty & (occupancy < 2)
```

## 3. Parameters
| Name | Default | Description |
|------|---------|-------------|
| `DW` | 32 | `tdata` width |
| `UW` | 1 | `tuser` width (>= 1; tie `s_tuser` to 0 if unused) |
| `AW` | 9 | Depth of the RAM = 2^AW words (output stage adds 2 more) |

## 4. Ports
| Port | Dir | Width | Description |
|------|-----|-------|-------------|
| `clk`, `rst` | in | 1 | Clock, synchronous reset (high) |
| `s_tdata/s_tlast/s_tuser/s_tvalid` | in | DW/1/UW/1 | Slave (write) stream |
| `s_tready` | out | 1 | = not full. Combinational from pointers, not from `s_tvalid` |
| `m_tdata/m_tlast/m_tuser/m_tvalid` | out | DW/1/UW/1 | Master (read) stream, registered |
| `m_tready` | in | 1 | Back-pressure from the consumer |
| `level` | out | AW+1 | Words currently in the RAM |
| `cfg_limit` | in | AW+1 | **Run-time usable RAM depth** (<= 2^AW); `s_tready` drops when `level >= cfg_limit` |
| `cfg_pf` | in | AW+1 | **Run-time** `prog_full` threshold |
| `prog_full` | out | 1 | `level >= cfg_pf` (e.g. to throttle an upstream producer early) |

## 5. Behaviour
* AXI4-Stream rules are honoured: once `m_tvalid` is high with `m_tready` low, `m_tdata/tlast/tuser` stay stable
  until accepted (tested).
* A beat is transferred when `valid & ready` on each side. Packet boundaries (`tlast`) are carried transparently;
  the FIFO is not packet-aware (no store-and-forward mode).
* Full-speed: 4000 beats in 4000 + small constant cycles with `m_tready` always high (tested).
* `m_tready` feeds only the read-enable of the RAM and the output-stage control, not the data path.

## 6. Instantiation
```verilog
axis_fifo #(.DW(64), .UW(4), .AW(10)) u_fifo (
    .clk(clk), .rst(rst),
    .s_tdata(rx_data), .s_tlast(rx_last), .s_tuser(rx_user), .s_tvalid(rx_valid), .s_tready(rx_ready),
    .m_tdata(tx_data), .m_tlast(tx_last), .m_tuser(tx_user), .m_tvalid(tx_valid), .m_tready(tx_ready),
    .level(fifo_level), .cfg_limit(11'd1024), .cfg_pf(11'd900), .prog_full(fifo_pf));
```

## 7. Verification
`tb/tb_axis_fifo.v` instantiates four configurations (random valid/ready, source-fast, sink-fast, full speed)
with 3-bit `tuser` and periodic `tlast`; checks data/tlast/tuser order, output stability during stall, and
throughput (4000 beats < 4020 cycles).

## 8. Limitations
Single clock (for CDC put an `async_fifo` in front/behind or use two `axis_fifo`s with it). No `tkeep/tstrb/tid/tdest`
(widen `tuser` to carry them). No cut-through/packet mode.

## FPGA and ASIC target
Every module has a `TARGET` parameter (`"FPGA"` by default, or `"ASIC"`). It is passed down to sub-modules. For this core the logic is the same for both targets: the RTL is plain synchronous Verilog with no vendor primitives, no latches and no `initial` blocks. Memories are written as arrays: they infer block or distributed RAM in an FPGA flow. In an ASIC flow they become flip-flop arrays; for larger sizes replace them with the foundry's memory-compiler macros behind the same interface. The testbench passes in both modes. Run `python scripts/run_tests.py --target ASIC axis_fifo` to repeat the tests in ASIC mode.

<!-- perf:begin -->
## Performance

Measured with Vivado 2026.2, out-of-context, post-route, on xcau10p-ffvb676-2-e (Artix UltraScale+, speed grade -2), default parameters, 300 MHz constraint.

![Performance of axis_fifo](fig_performance.svg)

| LUT | FF | DSP | BRAM | WNS (ns) | Est. Fmax |
|---:|---:|---:|---:|---:|---:|
| 76 | 92 | 0 | 0.5 | +1.325 | 498 MHz |

Timing is **met** at 300 MHz. Numbers change with the parameters, the part and the tool version; re-run `vivado/synth_ooc.tcl` for your configuration.

### Simulated waveform

Taken from this core's own testbench (Icarus Verilog), busiest 36-clock window:

![Waveform of axis_fifo](fig_waveform.svg)

<!-- perf:end -->
