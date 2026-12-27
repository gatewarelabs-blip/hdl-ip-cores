# riscv_rv32i - User Guide

## Overview
A small 32-bit processor for learning: it executes the RV32I base integer instructions one at a time through a
single AXI4-Lite master port. `rv32i_system` adds on-chip RAM and a peripheral port, so you can run programs that
drive the other cores of this library. It is not certified for RISC-V compliance.

## Modules
| Module | Contents |
|---|---|
| `riscv_rv32i` | The processor |
| `rv32i_ram` | AXI4-Lite block RAM with optional `INIT_FILE` |
| `rv32i_system` | Processor + RAM + one AXI4-Lite master port for peripherals |

## Parameters
| Name | Default | Description |
|---|---|---|
| `RESET_PC` | 0 | First instruction address (`riscv_rv32i`) |
| `AW` | 12 | RAM size, 2^AW words (`rv32i_system`, 12 = 16 KB) |
| `INIT_FILE` | "" | `$readmemh` program file, one word per line |
| `TARGET` | "FPGA" | "ASIC" ignores `INIT_FILE` |

## Ports
`aclk`, `aresetn` (synchronous, active low), the AXI4-Lite master, and:
| Port | Description |
|---|---|
| `halted`, `halt_cause[3:0]` | The core stopped; only reset restarts it |
| `halt_pc`, `halt_value` | Crash report: failing instruction address; illegal instruction word or faulting address |
| `retire_valid`, `retire_pc`, `retire_rd`, `retire_data` | One pulse per finished instruction, for tracing |

| halt_cause | Reason |
|---|---|
| 0 / 1 | Misaligned jump target / instruction bus error |
| 2 / 3 | Illegal instruction / EBREAK |
| 4 / 5 | Misaligned load / load bus error |
| 6 / 7 | Misaligned store / store bus error |
| 11 | ECALL |

## What it does and does not implement
All RV32I computational, load, store, jump and branch instructions; FENCE does nothing. No CSRs, interrupts,
multiply or divide (the advanced edition has them).

## Timing
With a memory that answers in one clock (`rv32i_ram`):
| Instruction | Clocks |
|---|---|
| ALU, LUI, AUIPC, jumps, branches | 5 |
| Load, store | 7 |

A bubble sort of 32 words (3575 instructions) takes 20814 clocks, 5.82 per instruction.

## Memory map of rv32i_system
| Address | Target |
|---|---|
| bit 31 = 0 | RAM (wraps every 2^AW words) |
| bit 31 = 1 | `p_*` AXI4-Lite port |

## Student example: blink LEDs
`docs/blink.hex` contains this program, with a delay of 5,000,000 loops (about 0.5 s per step at 100 MHz). Wire
`gpio` to the `p_*` port, so that its registers start at 0x80000000, and set `INIT_FILE("blink.hex")`.
```
      lui  x1, 0x80000       # x1 = gpio base address
      lui  x2, 0x10
      addi x2, x2, -1        # x2 = 0xFFFF
      sw   x2, 4(x1)         # DIR: all outputs
      addi x3, x0, 1
loop: sw   x3, 32(x1)        # TOGGLE LED 0
      lui  x4, 0x4c5
      addi x4, x4, -1216     # x4 = 5000000
wait: addi x4, x4, -1
      bne  x4, x0, wait
      jal  x0, loop
```
To write your own program, use a RISC-V assembler for `rv32i` (no compressed instructions), or the small assembler
in `tb/rv32i_model.py`:
```python
from rv32i_model import Asm
a = Asm()
a.li(5, 10); a.li(6, 32); a.op("add", 7, 5, 6); a.op("ecall")
open("prog.hex", "w").write("".join("%08x\n" % w for w in a.build()))
```

## Seeing what the hardware does
```
python tools/trace.py docs/blink.hex --max 12
```
prints each instruction with the clock it finished, the clocks it took and the register it wrote, taken from the
RTL itself. A run that ends in a fault prints the crash report. Needs Icarus Verilog.

## Limitations
No interrupts, CSRs, debug port or caches. One outstanding bus access. Vivado needs `INIT_FILE` added to the
project (or given with a full path) to fill the RAM. Not run on a board.

## Verification
* `tb/gen_vectors.py` writes test programs and runs them on a Python reference model (`tb/rv32i_model.py`); the
  results are stored in `tb/rv32i_vectors.v`.
* `tb/tb_riscv_rv32i.v` runs 41 programs (15,893 executed instructions) and compares every finished instruction
  (address, register, value), the data memory and the stop reason. All 40 RV32I mnemonics are executed: corner
  values for every operation, all branch conditions, all load and store alignments, 24 random programs and 12
  programs that must stop with a given cause. Half the programs run with random bus delays.
* `tb/tb_rv32i_system.v` runs the system with the `gpio` core.

The reference model was written for this library from the instruction set definition. It is not an official
model, and the official architecture test suite has not been run.

Run `python scripts/run_tests.py riscv_rv32i`, and `python scripts/run_tests.py --target ASIC riscv_rv32i` for the ASIC setting.

<!-- perf:begin -->
## Performance

Measured with Vivado 2026.2, out-of-context, post-route, on xcau10p-ffvb676-2-e (Artix UltraScale+, speed grade -2), default parameters, 300 MHz constraint.

![Performance of riscv_rv32i](fig_performance.svg)

| LUT | FF | DSP | BRAM | WNS (ns) | Est. Fmax |
|---:|---:|---:|---:|---:|---:|
| 901 | 411 | 0 | 4 | +0.740 | 386 MHz |

Timing is **met** at 300 MHz. Numbers change with the parameters, the part and the tool version; re-run `vivado/synth_ooc.tcl` for your configuration.

### Simulated waveform

Taken from this core's own testbench (Icarus Verilog), busiest 36-clock window:

![Waveform of riscv_rv32i](fig_waveform.svg)

<!-- perf:end -->
