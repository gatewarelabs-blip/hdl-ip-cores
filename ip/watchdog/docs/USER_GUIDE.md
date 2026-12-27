# watchdog - User Guide

## Overview
Resets the system when software stops responding. Software must write a key value regularly ("kick"). An optional
window also rejects kicks that come too early, which catches a program stuck in a tight loop around the kick.
Once enabled it cannot be switched off by software, and the reason for a reset is kept for the next start.

## Parameters
| Name | Default | Description |
|---|---|---|
| `RST_CYCLES` | 16 | Length of the `wdt_reset` pulse in clocks |
| `TARGET` | "FPGA" | No difference in this core |

## Bus interface
AXI4-Lite slave, 32-bit data, 8-bit byte address, one write and one read outstanding. `aclk`, `aresetn`
(synchronous, active low), and the usual `aw*`, `w*`, `b*`, `ar*`, `r*` signals. Write strobes are honoured except
where the register table says otherwise. Unmapped addresses answer `SLVERR` and have no effect. Connect several
peripherals to one CPU or bus master with `axil_crossbar`.

## Ports
| Port | Description |
|---|---|
| `por_n` | Power-on reset only (synchronous, active low). Keeps STATUS and the reset pulse alive across `aresetn` |
| `wdt_reset` | Active high, `RST_CYCLES` long |
| `irq` | Early warning |

## Registers
| Offset | Name | Description |
|---|---|---|
| 0x00 | CTRL | bit 0 enable. Set only; cleared by reset or expiry |
| 0x04 | TIMEOUT | Clocks without a kick before reset. Locked while enabled |
| 0x08 | WINDOW | A kick earlier than this many clocks fires (0 = no window). Locked while enabled |
| 0x0C | WARN | `irq` rises when the count reaches this value. Locked while enabled |
| 0x10 | KICK | Write 0xA5A55A5A with all four strobes |
| 0x14 | STATUS | bit 0 timeout, bit 1 early kick; write 1 to clear |
| 0x18 | COUNT | Clocks since the last kick (read only) |
| 0x1C | CHECKPOINT | Any value; write it as the program passes interesting places |
| 0x20 | LAST_CHECKPOINT | CHECKPOINT when the watchdog last fired (kept until power-on reset) |
| 0x24 | LAST_COUNT | Count when it fired |
| 0x28 | EXPIRIES | Times it has fired; write to clear |

## Finding where a program hung
Write a different CHECKPOINT before each step of the main loop. After a watchdog reset, STATUS says why and
LAST_CHECKPOINT says which step never finished.

## Wiring
```verilog
wire aresetn = por_n & ~wdt_reset;   // the watchdog resets everything, itself included
```

## Student example: 1 second watchdog at 100 MHz
Write 0x04=100000000, 0x0C=80000000, then 0x00=1. In the main loop write 0x10=0xA5A55A5A. At start-up read 0x14:
if bit 0 is set, the previous run hung.

## Limitations
It runs from the system clock, so it cannot detect a stopped clock. A safety product needs an independent clock and
a safety analysis; this core has neither.

## Verification
`tb/tb_watchdog.v` checks kicking, wrong-key and partial-write rejection, register locking, warning interrupt, exact timeout, pulse length (also with the reset fed back), STATUS surviving `aresetn` and the early-kick window.

Run `python scripts/run_tests.py watchdog`, and `python scripts/run_tests.py --target ASIC watchdog` for the ASIC setting.

<!-- perf:begin -->
## Performance

Measured with Vivado 2026.2, out-of-context, post-route, on xcau10p-ffvb676-2-e (Artix UltraScale+, speed grade -2), default parameters, 300 MHz constraint.

![Performance of watchdog](fig_performance.svg)

| LUT | FF | DSP | BRAM | WNS (ns) | Est. Fmax |
|---:|---:|---:|---:|---:|---:|
| 310 | 329 | 0 | 0 | +1.303 | 493 MHz |

Timing is **met** at 300 MHz. Numbers change with the parameters, the part and the tool version; re-run `vivado/synth_ooc.tcl` for your configuration.

### Simulated waveform

Taken from this core's own testbench (Icarus Verilog), busiest 36-clock window:

![Waveform of watchdog](fig_waveform.svg)

<!-- perf:end -->
