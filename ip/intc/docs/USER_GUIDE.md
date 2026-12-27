# intc - User Guide

## Overview
Combines up to 32 interrupt sources into one CPU interrupt line. Each source is level (active high) or rising-edge
sensitive, can be masked, and can be raised from software. Priority is fixed: source 0 is the highest.

## Parameters
| Name | Default | Description |
|---|---|---|
| `N` | 8 | Number of sources, 1 to 32 |
| `TARGET` | "FPGA" | Selects the synchroniser style of the inputs |

## Bus interface
AXI4-Lite slave, 32-bit data, 8-bit byte address, one write and one read outstanding. `aclk`, `aresetn`
(synchronous, active low), and the usual `aw*`, `w*`, `b*`, `ar*`, `r*` signals. Write strobes are honoured except
where the register table says otherwise. Unmapped addresses answer `SLVERR` and have no effect. Connect several
peripherals to one CPU or bus master with `axil_crossbar`.

## Registers
| Offset | Name | Description |
|---|---|---|
| 0x00 | ENABLE | 1 = source may interrupt |
| 0x04 | PENDING | Read pending sources; write 1 clears edge and software bits |
| 0x08 | EDGE | 1 = rising edge, 0 = high level |
| 0x0C | RAW | Synchronised inputs (read only) |
| 0x10 | CLAIM | Number + 1 of the highest priority enabled pending source, 0 if none |
| 0x14 | SOFT | Write 1 to set a pending bit |
| 0x18 | OVERRUN | An edge source fired again while pending: an event was merged. Write 1 to clear |

A level source stays pending while its input is high; clear it at the peripheral. A software-set bit is cleared
through PENDING.

## Ports
`irq_in[N-1:0]` (may be asynchronous; an edge source pulse must last at least one clock period plus setup, a level
source must stay until serviced), `irq_out`.

## Student example
Sources: 0 = timer, 1 = gpio. Write 0x08=0 (both level), 0x00=3. Interrupt handler:
```
n = read(0x10);                    // 1 = timer, 2 = gpio
if (n == 1) write(TIMER_STATUS, 1);
if (n == 2) write(GPIO_IRQ_STATUS, 0xFFFF);
```

## Limitations
No programmable priorities, nesting or threshold. Claiming does not clear anything.

## Verification
`tb/tb_intc.v` runs 150 rounds with random enable, edge / level selection, input patterns and software sets, and compares PENDING, RAW, CLAIM and `irq_out` with a model.

Run `python scripts/run_tests.py intc`, and `python scripts/run_tests.py --target ASIC intc` for the ASIC setting.

<!-- perf:begin -->
## Performance

Measured with Vivado 2026.2, out-of-context, post-route, on xcau10p-ffvb676-2-e (Artix UltraScale+, speed grade -2), default parameters, 300 MHz constraint.

![Performance of intc](fig_performance.svg)

| LUT | FF | DSP | BRAM | WNS (ns) | Est. Fmax |
|---:|---:|---:|---:|---:|---:|
| 75 | 69 | 0 | 0 | +1.926 | 711 MHz |

Timing is **met** at 300 MHz. Numbers change with the parameters, the part and the tool version; re-run `vivado/synth_ooc.tcl` for your configuration.

### Simulated waveform

Taken from this core's own testbench (Icarus Verilog), busiest 36-clock window:

![Waveform of intc](fig_waveform.svg)

<!-- perf:end -->
