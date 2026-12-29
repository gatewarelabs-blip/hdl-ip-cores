# crc_gen - User Guide (basic edition)

## 1. Overview
Parallel CRC engine that consumes DW bits per clock. Width, polynomial, initial value, reflection and final XOR are **compile-time parameters**; the bit-serial CRC function is unrolled at elaboration into a plain XOR tree (no tables, no RAM). One instance computes one CRC definition.

The **advanced edition** (commercial) takes width, polynomial, init, xor-out and reflection as run-time inputs so a single instance serves many standards.

## 2. Parameters
| Name | Default | Meaning |
|---|---|---|
| WIDTH | 32 | CRC width in bits |
| DW | 8 | Bits per clock, a multiple of 8. Byte 0 is `data[7:0]` |
| POLY | 32'h04C11DB7 | Polynomial, normal (MSB-first) form |
| INIT | 32'hFFFFFFFF | Initial register value (internal state domain) |
| REFLECT | 1 | 1 = LSB-first input and reflected output, 0 = MSB-first |
| XOROUT | 32'hFFFFFFFF | Value XORed onto the output |

## 3. Ports
| Port | Dir | Description |
|---|---|---|
| clk, rst | in | Clock, synchronous active-high reset (loads INIT) |
| init | in | Reload INIT (start of a frame). Has priority over `valid` |
| valid | in | `data` is consumed on this clock |
| data[DW-1:0] | in | Input word |
| crc[WIDTH-1:0] | out | Register value XOR XOROUT, valid the cycle after the last word |

## 4. Presets (check values for ASCII "123456789", all covered by the testbench)
| CRC | WIDTH | POLY | INIT | REFLECT | XOROUT | Check |
|---|---|---|---|---|---|---|
| CRC-32 (Ethernet) | 32 | 04C11DB7 | FFFFFFFF | 1 | FFFFFFFF | CBF43926 |
| CRC-16/ARC | 16 | 8005 | 0000 | 1 | 0000 | BB3D |
| CRC-16/CCITT-FALSE | 16 | 1021 | FFFF | 0 | 0000 | 29B1 |
| CRC-8 | 8 | 07 | 00 | 0 | 00 | F4 |

## 5. Usage
1. Pulse `init` (or reset) before each frame.
2. Present words with `valid` high; gaps are allowed.
3. Read `crc` one clock after the final word. Append it to the frame (byte order as your protocol requires).
4. To verify a received frame including its CRC, compare against the residue of your CRC definition.

## 6. Verification
Self-checking testbench (`tb/tb_crc_gen.v`): the four presets above against their published check values, plus a 32-bit-wide datapath that must equal the byte-wise result and an `init` check. Run: `python scripts/run_tests.py crc_gen`.

## 7. Limitations
One CRC definition per instance; DW must be a multiple of 8; no partial last word (use a DW = 8 engine for the tail).

## crc_check (counterpart)
`rtl/crc_check.v` verifies a received frame. Same parameters as `crc_gen`. Stream the payload with `valid`; mark the final word with `last` and present the received CRC field on `rx_crc` at that moment (same bit order as the `crc` output of `crc_gen`; for CRC-32 / Ethernet the four FCS bytes in transmission order, first byte in bits 7:0). One clock later `done` pulses with `ok` = (calculated == `rx_crc`) and the calculated value in `crc_calc`. Frames restart from INIT automatically, may follow each other back to back and may contain gaps in `valid`; `init` aborts a partial frame.
`tb/tb_crc_check.v` (run by `python scripts/run_tests.py crc_gen`) checks CRC-32 on 8 and 32-bit datapaths, CRC-16/CCITT-FALSE and CRC-16/ARC against a software model over 40 frames each: good frames, a flipped CRC bit, a flipped payload bit, with and without gaps, and the "123456789" check value. Broken versions (always ok, no restart, missing xor-out) were confirmed to fail.

## FPGA and ASIC target
Every module has a `TARGET` parameter (`"FPGA"` by default, or `"ASIC"`). It is passed down to sub-modules. For this core the logic is the same for both targets: the RTL is plain synchronous Verilog with no vendor primitives, no latches and no `initial` blocks. Run `python scripts/run_tests.py --target ASIC crc_gen` to repeat the tests in ASIC mode.

<!-- perf:begin -->
## Performance

Measured with Vivado 2026.2, out-of-context, post-route, on xcau10p-ffvb676-2-e (Artix UltraScale+, speed grade -2), default parameters, 300 MHz constraint.

![Performance of crc_gen](fig_performance.svg)

| LUT | FF | DSP | BRAM | WNS (ns) | Est. Fmax |
|---:|---:|---:|---:|---:|---:|
| 53 | 32 | 0 | 0 | +2.255 | >800 MHz |

Timing is **met** at 300 MHz. Numbers change with the parameters, the part and the tool version; re-run `vivado/synth_ooc.tcl` for your configuration.

### Simulated waveform

Taken from this core's own testbench (Icarus Verilog), busiest 36-clock window:

![Waveform of crc_gen](fig_waveform.svg)

<!-- perf:end -->

## Setup tool

`tools/crc_setup.py` (Python 3, standard library only) gives the parameters for this core, so you do not have
to work out bit order or the reflected `INIT` by hand.

```
python tools/crc_setup.py list
python tools/crc_setup.py verilog CRC-16/MODBUS --dw 32 --check
python tools/crc_setup.py calc CRC-32 --text 123456789
python tools/crc_setup.py identify 010300000002C40B 1103006B00037687
```

| Command | Result |
|---|---|
| `list` | the named CRCs the tool knows |
| `verilog` | `crc_gen` and `crc_check` instances to paste, for a named or a custom CRC |
| `calc` | the CRC of hex bytes, text or a file |
| `identify` | which named CRCs fit captured frames (payload followed by CRC) |

For a custom CRC give `--width`, `--poly`, `--init`, `--xorout` and, for MSB-first order, `--no-reflect`, using
the values as published. Note that with `REFLECT=1` the core's `INIT` parameter is the published value with its
bits reversed; the tool does this for you. `--check` needs Icarus Verilog and simulates both modules against
the tool's own calculation. The core has one `REFLECT` setting, so CRCs that reflect input but not output (or
the reverse) are not supported.

