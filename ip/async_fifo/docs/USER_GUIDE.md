# async_fifo - User Guide

## 1. Overview
Dual-clock FIFO for passing data safely between two unrelated clock domains. Gray-coded pointers cross through
two-flop synchronisers (`cdc_sync`); `wfull` and `rempty` are registered in their own domain.

| Item | Value |
|------|-------|
| Depth / width | `2**AW` x `DW` (AW >= 2) |
| Clocks | `wclk` (write) and `rclk` (read), any ratio |
| Read latency | 1 `rclk` (`rvalid`) |
| Flag latency | `wfull`/`rempty` are pessimistic by up to ~3 cycles of the *other* clock (safe) |

## 2. Block diagram
```
 wclk domain                                   rclk domain
 wr_en,wdata -> [bin->gray wptr] ---cdc_sync--> wgray_r -> empty compare -> rempty
 wfull <- compare <--cdc_sync--- [bin->gray rptr] <- rd_en
                    RAM  (written in wclk, read in rclk)
```

## 3. Parameters
| Name | Default | Description |
|------|---------|-------------|
| `DW` | 8 | Data width |
| `AW` | 4 | Address width (depth 2^AW), must be >= 2 |

## 4. Ports
| Port | Dir | Width | Description |
|------|-----|-------|-------------|
| `wclk` / `wrst` | in | 1 | Write clock / synchronous reset (high) |
| `wr_en` | in | 1 | Write request (dropped if `wfull`) |
| `wdata` | in | DW | Write data |
| `wfull` | out | 1 | Full (write domain) |
| `rclk` / `rrst` | in | 1 | Read clock / synchronous reset (high) |
| `rd_en` | in | 1 | Read request (dropped if `rempty`) |
| `rdata` | out | DW | Read data, valid with `rvalid` |
| `rvalid` | out | 1 | `rdata` valid (1 cycle after accepted `rd_en`) |
| `rempty` | out | 1 | Empty (read domain) |

## 5. Reset procedure
Both resets are synchronous. Hold `wrst` and `rrst` **both** asserted for at least 3 cycles of the slower clock
(they may be released at different times, but neither side may write/read until its own reset is released and
the other side has been reset at least once). After power-up this guarantees the synchronisers and pointers
are in a consistent state. Typical: derive each reset from a reset synchroniser in its own clock domain.

## 6. Constraints (Vivado)
Constrain the pointer crossings so the tool does not time them as synchronous paths; keep the Gray skew bounded:
```tcl
set_max_delay -datapath_only -from [get_cells -hier *wgray_reg*] -to [get_cells -hier *u_w2r/sr_reg[0]*] 8.0
set_max_delay -datapath_only -from [get_cells -hier *rgray_reg*] -to [get_cells -hier *u_r2w/sr_reg[0]*] 8.0
```
(use a value below one period of the faster clock). `report_cdc` should show only safe, synchronised crossings.

## 7. Usage example
```verilog
async_fifo #(.DW(16), .AW(9)) u_cdc (
    .wclk(clk_adc), .wrst(rst_adc), .wr_en(adc_valid & ~wfull), .wdata(adc_data), .wfull(wfull),
    .rclk(clk_sys), .rrst(rst_sys), .rd_en(~rempty),            .rdata(sys_data), .rvalid(sys_valid),
    .rempty(rempty));
```

## 8. Verification
`tb/tb_async_fifo.v`: 100 MHz write clock vs ~77 MHz read clock with unrelated phase, 3000 words in changing
traffic phases that hit both full and empty; strict order/data check and flag-exercise check.

## 9. Limitations
No almost-full/almost-empty or occupancy output (occupancy across clocks is inherently approximate).
Reset behaviour as in section 5.

## FPGA and ASIC target
Every module has a `TARGET` parameter (`"FPGA"` by default, or `"ASIC"`). It is passed down to sub-modules. For this core the logic is the same for both targets: the RTL is plain synchronous Verilog with no vendor primitives, no latches and no `initial` blocks. Memories are written as arrays: they infer block or distributed RAM in an FPGA flow. In an ASIC flow they become flip-flop arrays; for larger sizes replace them with the foundry's memory-compiler macros behind the same interface. The testbench passes in both modes. Run `python scripts/run_tests.py --target ASIC async_fifo` to repeat the tests in ASIC mode.

<!-- perf:begin -->
## Performance

Measured with Vivado 2026.2, out-of-context, post-route, on xcau10p-ffvb676-2-e (Artix UltraScale+, speed grade -2), default parameters, 300 MHz constraint.

![Performance of async_fifo](fig_performance.svg)

| LUT | FF | DSP | BRAM | WNS (ns) | Est. Fmax |
|---:|---:|---:|---:|---:|---:|
| 29 | 49 | 0 | 0 | +2.178 | >800 MHz |

Timing is **met** at 300 MHz. Numbers change with the parameters, the part and the tool version; re-run `vivado/synth_ooc.tcl` for your configuration.

### Simulated waveform

Taken from this core's own testbench (Icarus Verilog), busiest 36-clock window:

![Waveform of async_fifo](fig_waveform.svg)

<!-- perf:end -->
