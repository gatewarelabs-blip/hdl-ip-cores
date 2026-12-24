# sram_ctrl - User Guide

## 1. Overview
Controller for **asynchronous SRAM** (IS61WV / CY7C10xx class, 8, 16 or 32 bits wide, with CE#, OE#, WE# and byte
enables). It turns a simple request/response bus into correctly timed SRAM cycles, with all SRAM outputs registered.

## 2. Parameters
| Name | Default | Description |
|------|---------|-------------|
| `AW` | 18 | Address width |
| `DW` | 16 | Data width, a multiple of 8 |
| `T_RD` | 2 | Read: clocks from address stable to data sampled. Choose `>= ceil(tAA / Tclk)` |
| `T_AS` | 1 | Write: address setup before WE# falls. `>= ceil(tSA / Tclk)` |
| `T_WP` | 2 | Write: WE# low pulse. `>= ceil(tPWE / Tclk)`, also covers data setup tSD |
| `T_WH` | 1 | Write: hold after WE# rises. `>= ceil(max(tHA, tHD) / Tclk)` |

Each timing value is a number of controller clocks and must be at least 1. Read cycle = `T_RD + 1` clocks. Write
cycle = `T_AS + T_WP + T_WH + 1` clocks.

## 3. Ports
User side: `clk`, `rst` (synchronous, active high), `req_valid`, `req_ready`, `req_we`, `req_addr`, `req_wdata`,
`req_be` (1 = write that byte), `resp_valid`, `resp_rdata`.

SRAM side (all registered): `sram_addr`, `sram_dq_o`, `sram_dq_oe`, `sram_dq_i`, `sram_ce_n`, `sram_oe_n`, `sram_we_n`,
`sram_be_n`. Use a tri-state pad: `sram_dq = sram_dq_oe ? sram_dq_o : 'Z`.

## 4. Behaviour
* A request is accepted when `req_valid & req_ready`. `req_ready` is high only when the controller is idle.
* **Read:** `resp_valid` pulses once, with `resp_rdata`, `T_RD` clock edges after the edge that accepted the request.
* **Write:** no response. `req_ready` returning to 1 tells you the next request can start. Byte enables map to `sram_be_n`.
* One access at a time. Back-to-back accesses are separated by the full cycle time.

## 5. Choosing the timing values
Take the worst-case values from the datasheet at your supply and temperature, divide by the clock period, round
up, and add margin for pad and board delays. A too-small value can't be detected by the controller.

## 6. Verification
`tb/tb_sram_ctrl.v` connects four configurations (16, 8 and 32 bit data and a slow SRAM) to a behavioural SRAM model
that checks tAA, tSA, tPWE, tSD and tHD. A fifth instance with deliberately too-fast timing must be flagged, which
proves the checker works. Run with `python scripts/run_tests.py sram_ctrl`. Simulation only (Icarus Verilog); not
tested on hardware.

## 7. Limitations
* Asynchronous SRAM only. No synchronous (ZBT / NoBL) SRAM, no burst, no ECC, no AXI front end.
* The SRAM model uses ideal datasheet timing. Real boards need margin for skew and pad delays.

## FPGA and ASIC target
Every module has a `TARGET` parameter (`"FPGA"` by default, or `"ASIC"`). It is passed down to sub-modules. For this core the logic is the same for both targets: the RTL is plain synchronous Verilog with no vendor primitives, no latches and no `initial` blocks. Memories are written as arrays: they infer block or distributed RAM in an FPGA flow. In an ASIC flow they become flip-flop arrays; for larger sizes replace them with the foundry's memory-compiler macros behind the same interface. The testbench passes in both modes. Run `python scripts/run_tests.py --target ASIC sram_ctrl` to repeat the tests in ASIC mode.

<!-- perf:begin -->
## Performance

Measured with Vivado 2026.2, out-of-context, post-route, on xcau10p-ffvb676-2-e (Artix UltraScale+, speed grade -2), default parameters, 300 MHz constraint.

![Performance of sram_ctrl](fig_performance.svg)

| LUT | FF | DSP | BRAM | WNS (ns) | Est. Fmax |
|---:|---:|---:|---:|---:|---:|
| 38 | 76 | 0 | 0 | +1.904 | 700 MHz |

Timing is **met** at 300 MHz. Numbers change with the parameters, the part and the tool version; re-run `vivado/synth_ooc.tcl` for your configuration.

### Simulated waveform

Taken from this core's own testbench (Icarus Verilog), busiest 36-clock window:

![Waveform of sram_ctrl](fig_waveform.svg)

<!-- perf:end -->
