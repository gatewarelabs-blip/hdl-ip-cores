# timer - User Guide

## Overview
A 32-bit up counter with a prescaler, periodic or one-shot match, interrupt, a one-clock `tick_out` pulse and input
capture to measure external events.

## Parameters
| Name | Default | Description |
|---|---|---|
| `TARGET` | "FPGA" | Selects the synchroniser style of `capture_in` |

## Bus interface
AXI4-Lite slave, 32-bit data, 8-bit byte address, one write and one read outstanding. `aclk`, `aresetn`
(synchronous, active low), and the usual `aw*`, `w*`, `b*`, `ar*`, `r*` signals. Write strobes are honoured except
where the register table says otherwise. Unmapped addresses answer `SLVERR` and have no effect. Connect several
peripherals to one CPU or bus master with `axil_crossbar`.

## Registers
| Offset | Name | Description |
|---|---|---|
| 0x00 | CTRL | bit 0 run, bit 1 auto reload, bit 2 match interrupt enable, bit 3 capture interrupt enable |
| 0x04 | PRESCALE | 16 bit; one count every PRESCALE+1 clocks |
| 0x08 | PERIOD | Match value; a period lasts PERIOD+1 counts |
| 0x0C | COUNT | Current count, writable |
| 0x10 | STATUS | bit 0 match, bit 1 capture; write 1 to clear |
| 0x14 | CAPTURE | COUNT at the last rising edge of `capture_in` (read only) |
| 0x18 | INTERVAL | Clocks between the last two rising edges |
| 0x1C | INT_MIN | Shortest interval (0xFFFFFFFF until two edges) |
| 0x20 | INT_MAX | Longest interval |

Writing 0x18, 0x1C or 0x20 restarts the statistics. They count system clocks, whether or not the timer runs.

Without auto reload the timer stops at the first match (`run` reads back 0).

## Ports
`capture_in` (may be asynchronous), `tick_out`, `irq`.

## Student example: a 1 second tick at 100 MHz
PRESCALE = 99999 counts milliseconds, PERIOD = 999 matches once a second. Writes: 0x04=99999, 0x08=999, 0x00=7
(run, reload, interrupt). In the interrupt handler write 0x10=1.

To measure a pulse spacing, leave PERIOD at its reset value, set PRESCALE=99 (1 us steps), run the timer and read
CAPTURE after each edge; subtract two readings.

## Limitations
One match value and one capture input. The capture value includes about two clocks of synchroniser delay, which
cancels when you subtract two captures.

## Verification
`tb/tb_timer.v` measures the tick spacing for several prescaler and period values, one-shot mode, interrupt set and clear, input capture and the unmapped address response.

Run `python scripts/run_tests.py timer`, and `python scripts/run_tests.py --target ASIC timer` for the ASIC setting.

<!-- perf:begin -->
## Performance

Measured with Vivado 2026.2, out-of-context, post-route, on xcau10p-ffvb676-2-e (Artix UltraScale+, speed grade -2), default parameters, 300 MHz constraint.

![Performance of timer](fig_performance.svg)

| LUT | FF | DSP | BRAM | WNS (ns) | Est. Fmax |
|---:|---:|---:|---:|---:|---:|
| 266 | 305 | 0 | 0 | +1.442 | 529 MHz |

Timing is **met** at 300 MHz. Numbers change with the parameters, the part and the tool version; re-run `vivado/synth_ooc.tcl` for your configuration.

### Simulated waveform

Taken from this core's own testbench (Icarus Verilog), busiest 36-clock window:

![Waveform of timer](fig_waveform.svg)

<!-- perf:end -->
