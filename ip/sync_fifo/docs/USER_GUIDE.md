# sync_fifo - User Guide

## 1. Overview
Single-clock FIFO with registered (BRAM-friendly) read port, occupancy output and **run-time programmable usable depth and
programmable full / empty thresholds**.

| Item | Value |
|------|-------|
| Depth | `2**AW` words |
| Width | `DW` bits |
| Throughput | 1 write and 1 read per clock simultaneously |
| Read latency | 1 clock (`dout_valid` flags the data) |
| Reset | synchronous, active high, clears pointers only (RAM is never reset) |

## 2. Block diagram
``
 wr_en,din --> [ write ptr ] --> RAM (AW addr) --> [dout reg] --> dout
 rd_en     --> [ read  ptr ] ----^                     dout_valid
        full / empty / level  <-- (wptr - rptr, extra wrap bit)
``

## 3. Parameters
| Name | Default | Description |
|------|---------|-------------|
| `DW` | 8 | Data width. |
| `AW` | 4 | Address width; depth = 2^AW. |

## 4. Ports
| Port | Dir | Width | Description |
|------|-----|-------|-------------|
| `clk`, `rst` | in | 1 | Clock, synchronous reset (high). |
| `wr_en` | in | 1 | Write request. Ignored when `full`. |
| `din` | in | DW | Write data. |
| `full` | out | 1 | No space. |
| `rd_en` | in | 1 | Read request. Ignored when `empty`. |
| `dout` | out | DW | Read data, valid in the cycle `dout_valid`=1 (one cycle after the accepted `rd_en`). |
| `dout_valid` | out | 1 | `dout` holds requested data. |
| `empty` | out | 1 | No data. |
| `level` | out | AW+1 | Number of stored words (0 .. 2^AW). |
| `cfg_limit` | in | AW+1 | **Run-time usable depth** (<= 2^AW): `full` is asserted when `level >= cfg_limit`. Tie to `2**AW` for the whole memory. |
| `cfg_pf` | in | AW+1 | `prog_full` is high when `level >= cfg_pf` (early warning / watermark for flow control) |
| `cfg_pe` | in | AW+1 | `prog_empty` is high when `level <= cfg_pe` |
| `prog_full`, `prog_empty` | out | 1 | Programmable flags (combinational from `level`) |

## 5. Behaviour
* A write takes effect when `wr_en & ~full`; a read when `rd_en & ~empty`. Over/under-run requests are silently dropped.
* Simultaneous read and write at any occupancy are legal. At `empty` a write and a read in the same cycle: the read
  is refused (empty), the write is stored.
* `dout` holds its value between reads (no clearing), so only sample it with `dout_valid`.
* All flags are combinational functions of the two pointer registers (no extra flag registers, no flag latency).

## 6. Timing diagram (read)
``
clk        _/-\_/-\_/-\_/-\_
rd_en      ___/-----\_______      (empty = 0)
dout_valid _______/-----\____     one cycle after each accepted rd_en
dout       ------<D0 ><D1 >--
``

## 7. Instantiation
``verilog
sync_fifo #(.DW(32), .AW(10)) u_fifo (
    .clk(clk), .rst(rst),
    .wr_en(push), .din(push_data), .full(fifo_full),
    .rd_en(pop),  .dout(pop_data), .dout_valid(pop_valid), .empty(fifo_empty),
    .level(fifo_level));
``
For first-word-fall-through behaviour or tdata/tlast packaging use `axis_fifo`.

## 8. Resource mapping notes
Memory is a simple dual-port RAM without reset, written and read in one `always` block - Vivado infers block RAM
for large depths and distributed RAM for small ones. Force with `(* ram_style = "block" *)` / `"distributed"` on `mem`.
Utilisation depends on part and version; run `vivado/synth_ooc.tcl` for numbers.

## 9. Verification
`tb/tb_sync_fifo.v`: 20 000 cycles of random traffic with phases that drive the FIFO full and empty; a reference
queue checks every word, the `level`, `full` and `empty` flags each cycle, then a drain checks complete delivery.

## 10. Limitations
Single clock only (use `async_fifo` for CDC). Read latency is 1 clock - the data path is not FWFT.

## Run-time configuration notes
* Change `cfg_limit` / `cfg_pf` / `cfg_pe` at any time. Lowering `cfg_limit` below the current `level` simply keeps `full` high until
  the FIFO drains; no data is lost. For the cleanest behaviour change it while the FIFO is empty.
* Verification: `tb/tb_sync_fifo.v` checks `full`, `prog_full` and `prog_empty` against the model on every cycle, then drains the FIFO,
  re-programs `cfg_limit = 5`, `cfg_pf = 3`, `cfg_pe = 1` and repeats the random traffic test.

## FPGA and ASIC target
Every module has a `TARGET` parameter (`"FPGA"` by default, or `"ASIC"`). It is passed down to sub-modules. For this core the logic is the same for both targets: the RTL is plain synchronous Verilog with no vendor primitives, no latches and no `initial` blocks. Memories are written as arrays: they infer block or distributed RAM in an FPGA flow. In an ASIC flow they become flip-flop arrays; for larger sizes replace them with the foundry's memory-compiler macros behind the same interface. The testbench passes in both modes. Run `python scripts/run_tests.py --target ASIC sync_fifo` to repeat the tests in ASIC mode.

<!-- perf:begin -->
## Performance

Measured with Vivado 2026.2, out-of-context, post-route, on xcau10p-ffvb676-2-e (Artix UltraScale+, speed grade -2), default parameters, 300 MHz constraint.

![Performance of sync_fifo](fig_performance.svg)

| LUT | FF | DSP | BRAM | WNS (ns) | Est. Fmax |
|---:|---:|---:|---:|---:|---:|
| 29 | 19 | 0 | 0 | +1.754 | 633 MHz |

Timing is **met** at 300 MHz. Numbers change with the parameters, the part and the tool version; re-run `vivado/synth_ooc.tcl` for your configuration.

### Simulated waveform

Taken from this core's own testbench (Icarus Verilog), busiest 36-clock window:

![Waveform of sync_fifo](fig_waveform.svg)

<!-- perf:end -->
