# riscv_rv32i - Design notes

Survey date: 25 December 2026. It was a web search of public pages, not an exhaustive review of the market or a
patent search. "Not found" means not found in the sources listed, nothing stronger.

## What exists
| Core | Shape | Relevant to students |
|---|---|---|
| SERV | bit-serial, smallest | 32+ clocks per operation |
| PicoRV32 | multi-cycle, area focused | mature and widely used |
| NEORV32 | microcontroller SoC in VHDL | far more peripherals and features than this core |
| Ibex, VexRiscv | pipelined, configurable | much more capable |
| Ripes | instruction set simulator with pipeline views | not RTL, does not run on the FPGA |

This core is **not** smaller, faster or more complete than these. Its aim is to be short enough to read in one
sitting.

## What this core adds
* A hardware crash report: `halt_cause`, `halt_pc`, `halt_value`, so a failing program can be diagnosed on a board
  with three signals and no debugger.
* `tools/trace.py`: runs a program on this RTL and prints every instruction with its real clock cost.

Instruction tracers exist in larger projects, so tracing itself is not new. The point is that it works here with
only Icarus Verilog and Python, with no toolchain or debugger.

## What is measured
* 41 test programs: every instruction retires identically to the reference model, and `halt_pc` / `halt_value`
  match it for each of the programs that stop on a fault (including bus errors).
* Clocks per instruction with one-clock memory: 5 (7 for loads and stores).
Area and clock speed are in the Performance section of the user guide.

## Patents
No patent search was done for this feature. The technique is a long-established one, as far as we know; that is not legal advice.

## Sources
* [How to pick a RISC-V soft core (LibFPGA)](https://libfpga.com/blog/picking-a-riscv-soft-core)
* [awesome-riscv list](https://github.com/drom/awesome-riscv)
* [LiteX CPU list](https://github.com/enjoy-digital/litex/wiki/CPUs)
* [Ripes overview](https://www.techbloat.com/ripes-risc-v-simulator.html)
