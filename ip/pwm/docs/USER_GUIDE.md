# pwm - User Guide

## Overview
Several PWM outputs that share one time base, for LED dimming, servo motors, fans and simple audio. Period and duty
changes take effect at the start of the next period, so the outputs never glitch.

## Parameters
| Name | Default | Description |
|---|---|---|
| `CHANNELS` | 4 | 1 to 8 outputs |
| `CW` | 16 | Counter width |
| `TARGET` | "FPGA" | No difference in this core |

## Bus interface
AXI4-Lite slave, 32-bit data, 8-bit byte address, one write and one read outstanding. `aclk`, `aresetn`
(synchronous, active low), and the usual `aw*`, `w*`, `b*`, `ar*`, `r*` signals. Write strobes are honoured except
where the register table says otherwise. Unmapped addresses answer `SLVERR` and have no effect. Connect several
peripherals to one CPU or bus master with `axil_crossbar`.

## Registers
| Offset | Name | Description |
|---|---|---|
| 0x00 | CTRL | bit 0 enable, bit 1 centre aligned |
| 0x04 | PRESCALE | One counter step every PRESCALE+1 clocks |
| 0x08 | PERIOD | Steps per period (edge aligned) or per half period (centre aligned) |
| 0x0C | POLARITY | Bit n inverts channel n |
| 0x10+4n | DUTY n | Active steps; a value of PERIOD or more means always active |
| 0x30+4n | FRAC n | 0..15: this many of every 16 periods get one extra step (average duty = DUTY + FRAC/16) |

## Frequency and duty
* Edge aligned: `f_pwm = f_clk / ((PRESCALE+1) * PERIOD)`
* Centre aligned: `f_pwm = f_clk / (2 * (PRESCALE+1) * PERIOD)`
* Duty cycle: `DUTY / PERIOD` in both modes.

## Student example: a servo motor at 100 MHz
A hobby servo wants a 20 ms period with a 1 to 2 ms pulse. PRESCALE = 99 gives a 1 us step, PERIOD = 20000 gives
20 ms, DUTY = 1500 puts the servo in the middle. Writes: 0x04=99, 0x08=20000, 0x10=1500, 0x00=1.

## Limitations
All channels share PERIOD. No dead time or fault input (see the advanced edition). Writing CTRL does not realign a
running counter; disable and enable to restart it.

## Verification
`tb/tb_pwm.v` measures the high time of all four channels over three periods for 24 random settings (both alignments, three prescaler values, random polarity, 0 % and 100 %), and checks that a duty change during operation produces only old or new pulse widths.

Run `python scripts/run_tests.py pwm`, and `python scripts/run_tests.py --target ASIC pwm` for the ASIC setting.

<!-- perf:begin -->
## Performance

Measured with Vivado 2026.2, out-of-context, post-route, on xcau10p-ffvb676-2-e (Artix UltraScale+, speed grade -2), default parameters, 300 MHz constraint.

![Performance of pwm](fig_performance.svg)

| LUT | FF | DSP | BRAM | WNS (ns) | Est. Fmax |
|---:|---:|---:|---:|---:|---:|
| 239 | 276 | 0 | 0 | +1.037 | 435 MHz |

Timing is **met** at 300 MHz. Numbers change with the parameters, the part and the tool version; re-run `vivado/synth_ooc.tcl` for your configuration.

### Simulated waveform

Taken from this core's own testbench (Icarus Verilog), busiest 36-clock window:

![Waveform of pwm](fig_waveform.svg)

<!-- perf:end -->
