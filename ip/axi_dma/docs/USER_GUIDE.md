# axi_dma - User Guide

## 1. Overview
Memory-to-memory DMA engine with one AXI4 master port. You give it a source address, a destination address
and a word count, pulse `start`, and it copies the data in INCR bursts.

## 2. Parameters
| Name | Default | Description |
|------|---------|-------------|
| `AW` | 32 | Address width |
| `DW` | 32 | Data width. Addresses must be aligned to `DW/8` bytes |
| `LW` | 16 | Width of the word counter (maximum transfer = 2^LW - 1 words) |
| `MAXBEATS` | 16 | Maximum beats per burst, 1 to 256 |

## 3. Ports
Control: `clk`, `rstn` (synchronous, active low), `start` (pulse, ignored while busy), `src_addr`, `dst_addr`,
`len_words`, `busy`, `done` (one-clock pulse), `err`.

AXI4 master: read address (`araddr`, `arlen`, `arsize`, `arburst`, `arvalid`, `arready`), read data (`rdata`, `rresp`,
`rlast`, `rvalid`, `rready`), write address (`awaddr`, `awlen`, `awsize`, `awburst`, `awvalid`, `awready`), write data
(`wdata`, `wstrb`, `wlast`, `wvalid`, `wready`) and write response (`bresp`, `bvalid`, `bready`).
No AXI IDs are generated: tie `awid/arid` to 0 outside.

## 4. Behaviour
* The copy is split into INCR bursts of at most `MAXBEATS` beats. A burst never crosses a 4 KB boundary on the source
  or the destination side (AXI rule), so unaligned-to-4K start addresses give shorter first bursts.
* **Store and forward:** each chunk is read completely into an internal buffer and then written. Reads and writes
  do not overlap, so throughput is about half of the bus rate.
* Burst size is always the full bus width, strobes all ones, one outstanding burst per direction.
* `busy` is high from `start` until the last write response. `done` pulses once at completion (also for `len_words = 0`).
* `err` is set when any read or write response is not OKAY. The transfer then stops after the offending burst, and no
  write data is sent for a chunk whose read failed. `err` clears at the next `start`. A partial copy may already be done.

## 5. Usage
```verilog
axi_dma #(.AW(32), .DW(32), .MAXBEATS(16)) u_dma (.clk(clk), .rstn(rstn),
    .start(go), .src_addr(32'h2000_0000), .dst_addr(32'h3000_0000), .len_words(16'd1024),
    .busy(busy), .done(done), .err(err), /* AXI master ports ... */);
```
Hold `src_addr`, `dst_addr` and `len_words` stable only at the `start` pulse. They are captured then.

## 6. Verification
`tb/tb_axi_dma.v` uses a 64 KB AXI slave model with random ready and latency. It checks that no burst crosses 4 KB,
burst length, size and type, `wlast`, alignment, and the copied data, over directed and 40 random copies. It also
injects read-error and write-error windows and checks the partial copy and that `err` clears on the next transfer.
Run with `python scripts/run_tests.py axi_dma`. Simulation with Icarus Verilog; see Performance for the Vivado results.

## 7. Limitations
* Single descriptor, no scatter-gather, no interrupt, no register interface.
* Always incrementing addresses, always aligned full-width transfers.
* Store-and-forward: the buffer holds one burst (`MAXBEATS` words), so a larger `MAXBEATS` uses more memory.

## FPGA and ASIC target
Every module has a `TARGET` parameter (`"FPGA"` by default, or `"ASIC"`). It is passed down to sub-modules. For this core the logic is the same for both targets: the RTL is plain synchronous Verilog with no vendor primitives, no latches and no `initial` blocks. Memories are written as arrays: they infer block or distributed RAM in an FPGA flow. In an ASIC flow they become flip-flop arrays; for larger sizes replace them with the foundry's memory-compiler macros behind the same interface. The testbench passes in both modes. Run `python scripts/run_tests.py --target ASIC axi_dma` to repeat the tests in ASIC mode.

<!-- perf:begin -->
## Performance

Measured with Vivado 2026.2, out-of-context, post-route, on xcau10p-ffvb676-2-e (Artix UltraScale+, speed grade -2), default parameters, 300 MHz constraint.

![Performance of axi_dma](fig_performance.svg)

| LUT | FF | DSP | BRAM | WNS (ns) | Est. Fmax |
|---:|---:|---:|---:|---:|---:|
| 170 | 162 | 0 | 0 | +0.686 | 378 MHz |

Timing is **met** at 300 MHz. Numbers change with the parameters, the part and the tool version; re-run `vivado/synth_ooc.tcl` for your configuration.

### Simulated waveform

Taken from this core's own testbench (Icarus Verilog), busiest 36-clock window:

![Waveform of axi_dma](fig_waveform.svg)

<!-- perf:end -->
