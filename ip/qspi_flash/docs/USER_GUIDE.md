# qspi_flash - QSPI NOR flash controller with execute-in-place

## 1. Overview

`qspi_flash` puts a serial NOR flash in your address map. Reads of the XIP window fetch from the flash, so a
processor can run code from it. Program, erase and status commands are started through registers and run
entirely in hardware: write enable, a check that it took effect, the command, and busy polling. A read that
arrives in the meantime waits, so it never returns data from a busy device.

The **advanced edition** adds run-time commands, lanes, dummy cycles, address width and clock divider,
continuous read, a read cache with sequential streaming, automatic erase/program suspend so reads continue
during an erase, and a user command for SFDP and other instructions.

## 2. Parameters

| Parameter | Default | Meaning |
|---|---|---|
| `TARGET` | `"FPGA"` | `"FPGA"` or `"ASIC"`; same logic |
| `READ_MODE` | `"QUAD_IO"` | `"SINGLE"` (1-1-1), `"QUAD_OUT"` (1-1-4) or `"QUAD_IO"` (1-4-4) |
| `ADDR_BYTES` | 3 | 3, or 4 together with the 4-byte opcodes |
| `CLK_DIV` | 3 | SCK = clk / (2 x `CLK_DIV`), 1 to 255 |
| `RX_DELAY` | 0 | extra clk cycles (0 to 7) before the input pins are sampled |
| `PROG_QUAD` | 0 | 1 = quad input page program |
| `CS_HIGH` | 16 | clk cycles CS# stays high between commands (9 or more; meet the flash tSHSL) |
| `CMD_READ_SINGLE`, `_QUAD_OUT`, `_QUAD_IO` | 0Bh, 6Bh, EBh | read opcodes |
| `DUMMY_SINGLE`, `_QUAD_OUT`, `_QUAD_IO` | 8, 8, 4 | dummy clocks (for `QUAD_IO`, after the mode byte) |
| `CMD_PROGRAM`, `_QUAD` | 02h, 32h | page program opcodes |
| `CMD_ERASE_SECTOR`, `_BLOCK`, `_CHIP` | 20h, D8h, C7h | erase opcodes |
| `CMD_WRITE_SR2` | 31h | write status register 2 |

Check every opcode and dummy count against your flash data sheet. The defaults follow the Winbond W25Q family.

## 3. Ports

| Ports | Meaning |
|---|---|
| `clk`, `rst` | clock; synchronous reset, active high |
| `s_mem_*` | AXI4-Lite XIP window, 32-bit reads. Writes answer SLVERR |
| `s_reg_*` | AXI4-Lite registers, 9-bit byte address, full-word writes |
| `qspi_sck`, `qspi_cs_n` | flash clock (mode 0) and chip select |
| `qspi_io_o[3:0]`, `qspi_io_oe[3:0]`, `qspi_io_i[3:0]` | data pins; `oe` = 1 drives. Make the tri-state buffers in your top level |

## 4. Registers

| Offset | Name | Access | Contents |
|---|---|---|---|
| 0x00 | CTRL | W | 1 program, 2 erase 4 KB, 3 erase 64 KB, 4 erase chip, 5 read status, 6 write status-2, 7 read JEDEC ID |
| 0x04 | STATUS | R | [0] busy, [1] done, [2] error, [3] ready, [15:8] SR1, [23:16] SR2 (after op 5) |
| 0x08 | ADDR | RW | flash byte address |
| 0x0C | LEN | RW | bytes to program, 1 to 256, within one 256-byte page |
| 0x10 | ID | R | {capacity, type, manufacturer} after op 7 |
| 0x14 | WSR | RW | value written by op 6 |
| 0x100-0x1FF | BUF | W | page buffer; first byte is bits [7:0] of 0x100 |

`error` is set by a CTRL write while busy, a program that is empty or crosses a page, a register or buffer write
while busy, a write enable that did not take effect, or no flash answering at start-up.

## 5. Using it

1. After reset the core leaves any continuous-read mode, sends resume, and waits until the flash is not busy.
   `ready` then rises. Reads issued earlier simply wait.
2. **Quad modes need the flash Quad Enable bit.** Many parts ship with it set. If not, write 0x02 to WSR and
   start op 6 (Winbond style; other vendors keep the bit elsewhere) before the first XIP read.
3. Erase: write ADDR, then CTRL = 2. Program: fill BUF, write ADDR and LEN, then CTRL = 1. Poll `busy`.
4. Software that runs from this flash may start an erase, but its next instruction fetch waits until the erase
   ends (for a 4 KB sector typically tens of milliseconds, at worst hundreds). Run time-critical code from RAM
   or use the advanced edition.

## 6. Speed, and the I/O timing it assumes

Each AXI read is a complete flash transaction. Clocks of SCK per 32-bit word: `SINGLE` 72, `QUAD_OUT` 48,
`QUAD_IO` 28; add `CS_HIGH` clk cycles and a few cycles of control.

The core samples an input one **full SCK period** after the SCK edge that launched it. The period must therefore
cover:

> FPGA clock-to-pad of SCK + board delay (both ways) + flash clock-to-output (tCLQV) + FPGA input setup

With an assumed 3 ns + 1 ns + 6 ns + 1 ns that is 11 ns, about 90 MHz. **These are assumptions, not measured
or analysed figures.** With a 300 MHz clk: `CLK_DIV` = 3 gives SCK 50 MHz (default, comfortable), 2 gives
75 MHz (needs the budget above to hold), 1 gives 150 MHz, which is beyond the 133 MHz of the part used as
reference. The simulation passes at 75 MHz with 3 ns output and 1 ns input pad delays and tCLQV = 6 ns.

For the FPGA build you should:

- keep the output and input registers close to the pads (`set_property IOB TRUE`, and check the placement
  report: `sck` also feeds back into logic, so it may need replicating);
- constrain the pins (`set_output_delay` / `set_input_delay` against a generated clock on SCK, or
  `set_max_delay`), using your flash data sheet and board numbers;
- add `RX_DELAY` if the round trip is longer than the budget.

## 7. The configuration flash and the STARTUP primitive

On many FPGAs the clock pin of the boot flash is not an ordinary I/O. This is device specific and not part of
the core.

**UltraScale / UltraScale+** (`STARTUPE3`): clock, chip select and D0-D3 of the configuration flash all go
through the primitive. Sketch (not simulated or built here):

```verilog
wire [3:0] io_i;
STARTUPE3 u_startup (
    .USRCCLKO(qspi_sck), .USRCCLKTS(1'b0),
    .FCSBO(qspi_cs_n),   .FCSBTS(1'b0),
    .DO(qspi_io_o),      .DTS(~qspi_io_oe),   .DI(io_i),
    .GSR(1'b0), .GTS(1'b0), .KEYCLEARB(1'b1), .PACK(1'b0),
    .USRDONEO(1'b1), .USRDONETS(1'b1),
    .CFGCLK(), .CFGMCLK(), .EOS(), .PREQ());
```

The configuration user guide (UG570) notes that the first few `USRCCLKO` edges after configuration are not
passed to the pin; the core starts with 8 clocks with CS# high, which absorbs them. The primitive adds its own
delay to SCK and data: take it from the device data sheet for your I/O budget.

**7 series** (`STARTUPE2`): only the clock goes through the primitive (`USRCCLKO`); the other pins are ordinary
I/O. **ASIC and other FPGAs:** use normal pads.

## 8. Verification

`python scripts/run_tests.py qspi_flash` and `--target ASIC`: 700 checks over five configurations (single,
quad output with quad program, quad I/O at two dividers, 4-byte addresses): sequential and random reads,
status, JEDEC ID, program, sector, block and chip erase, reads during program and erase, rejected requests,
and a reset in the middle of an erase.

The flash in the testbench (`tb/spi_nor_model.v`) is **our own behavioural model, not a vendor model**. It was
written from a public data sheet by the same author as the core, so it cannot catch a misreading of that data
sheet. Busy times are shortened.

## 9. Limitations

- One XIP read at a time, no bursts, no cache (see the advanced edition).
- No DTR/DDR, no QPI, no octal.
- A flash left in QPI mode or deep power-down by other software is not recovered.
- No timeout: a flash that stays busy for ever stalls reads.
- Program and erase are not protected against software mistakes; use the flash's block protection.
- **Not yet tried on hardware.**

<!-- perf:begin -->
## Performance

Measured with Vivado 2026.2, out-of-context, post-route, on xcau10p-ffvb676-2-e (Artix UltraScale+, speed grade -2), default parameters, 300 MHz constraint.

![Performance of qspi_flash](fig_performance.svg)

| LUT | FF | DSP | BRAM | WNS (ns) | Est. Fmax |
|---:|---:|---:|---:|---:|---:|
| 449 | 453 | 0 | 0 | +1.322 | 497 MHz |

Timing is **met** at 300 MHz. Numbers change with the parameters, the part and the tool version; re-run `vivado/synth_ooc.tcl` for your configuration.

### Simulated waveform

Taken from this core's own testbench (Icarus Verilog), busiest 36-clock window:

![Waveform of qspi_flash](fig_waveform.svg)

<!-- perf:end -->

The timing covers paths inside the core only; the flash pins are not constrained or timed (section 6).
