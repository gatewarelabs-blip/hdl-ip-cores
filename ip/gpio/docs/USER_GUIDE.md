# gpio - User Guide

## Overview
General purpose input / output pins that software controls: LEDs, switches, buttons, chip selects. Each pin has a
direction bit, inputs are synchronised, and either edge can raise an interrupt. SET, CLR and TOGGLE registers
change single pins without a read-modify-write.

## Parameters
| Name | Default | Description |
|---|---|---|
| `WIDTH` | 16 | Number of pins, 1 to 32 |
| `LOG_DEPTH` | 16 | Edge recorder entries: 0 (removed) or a power of two up to 128 |
| `TARGET` | "FPGA" | "FPGA" or "ASIC"; selects the synchroniser style |

## Bus interface
AXI4-Lite slave, 32-bit data, 8-bit byte address, one write and one read outstanding. `aclk`, `aresetn`
(synchronous, active low), and the usual `aw*`, `w*`, `b*`, `ar*`, `r*` signals. Write strobes are honoured except
where the register table says otherwise. Unmapped addresses answer `SLVERR` and have no effect. Connect several
peripherals to one CPU or bus master with `axil_crossbar`.

## Registers
| Offset | Name | Access | Description |
|---|---|---|---|
| 0x00 | OUT | R/W | Output values |
| 0x04 | DIR | R/W | 1 = the pin is an output (`gpio_oe`) |
| 0x08 | IN | R | Pin values after a 2-flop synchroniser |
| 0x0C | RISE_EN | R/W | Record rising edges of these pins |
| 0x10 | FALL_EN | R/W | Record falling edges of these pins |
| 0x14 | IRQ_STATUS | R/W1C | Recorded edges; `irq` is high while any bit is set |
| 0x18 | SET | W | 1 bits set OUT |
| 0x1C | CLR | W | 1 bits clear OUT |
| 0x20 | TOGGLE | W | 1 bits invert OUT |
| 0x24 | LOG_STATUS | R/W | bits 7:0 entries, bit 8 overflow (write 1 clears); write bit 31 to flush |
| 0x28 | LOG_TIME | R | Clock count of the oldest entry |
| 0x2C | LOG_PINS | R | Pins of the oldest entry; **reading removes it** |

## Edge recorder
Every clock in which an edge enabled in RISE_EN / FALL_EN occurs, the pins and a free-running 32-bit clock count
are stored. To measure button bounce: enable both edges of the button, press it, then read LOG_TIME and LOG_PINS
until LOG_STATUS is 0. Subtract successive times to get the spacing in clocks. When the recorder is full, new
events are dropped and the overflow bit is set.

## Pins
`gpio_in`, `gpio_out`, `gpio_oe` and `irq`. In your top level:
```verilog
assign pin[i] = gpio_oe[i] ? gpio_out[i] : 1'bz;
assign gpio_in[i] = pin[i];
```

## Student example: blink an LED and watch a button
Pin 0 drives an LED, pin 8 is a button. These are the bus writes and reads software performs:

| Step | Access | Meaning |
|---|---|---|
| 1 | write 0x04 = 0x0001 | pin 0 is an output |
| 2 | write 0x0C = 0x0100 | remember button presses |
| 3 | write 0x20 = 0x0001 | toggle the LED; repeat after a delay |
| 4 | read 0x14 | bit 8 set: the button was pressed |
| 5 | write 0x14 = 0x0100 | clear it |

`riscv_rv32i` has a simulated program that does the first and third steps.

## Limitations
No debouncing (a mechanical button can record several edges), no pull-up control, no per-pin interrupt outputs.

## Verification
`tb/tb_gpio.v` checks reset values, direction, byte strobes, 60 random SET / CLR / TOGGLE / write operations against a model, input synchronising, rising and falling edge selection, interrupt clearing and unmapped accesses.

Run `python scripts/run_tests.py gpio`, and `python scripts/run_tests.py --target ASIC gpio` for the ASIC setting.

<!-- perf:begin -->
## Performance

Measured with Vivado 2026.2, out-of-context, post-route, on xcau10p-ffvb676-2-e (Artix UltraScale+, speed grade -2), default parameters, 300 MHz constraint.

![Performance of gpio](fig_performance.svg)

| LUT | FF | DSP | BRAM | WNS (ns) | Est. Fmax |
|---:|---:|---:|---:|---:|---:|
| 218 | 208 | 0 | 0 | +1.535 | 556 MHz |

Timing is **met** at 300 MHz. Numbers change with the parameters, the part and the tool version; re-run `vivado/synth_ooc.tcl` for your configuration.

### Simulated waveform

Taken from this core's own testbench (Icarus Verilog), busiest 36-clock window:

![Waveform of gpio](fig_waveform.svg)

<!-- perf:end -->
