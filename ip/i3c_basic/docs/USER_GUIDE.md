# i3c_basic (basic) - User Guide

## 1. Overview
A controller (`i3c_controller`) and a target (`i3c_target`) for **MIPI I3C Basic**, SDR mode, written from the public
MIPI I3C Basic v1.2 specification (with Errata 01). Plain synthesisable Verilog, no processor and no tables to fill by software.

**This core is not certified, not conformance tested and not endorsed by MIPI Alliance.** MIPI and I3C are trademarks of
MIPI Alliance.

### Patent terms: read before you build a product
The MIT licence of this code covers the code only. It grants no rights to MIPI patents. I3C Basic comes with MIPI's
supplemental patent licensing terms (**Annex G** of v1.2; earlier editions and some web pages call it Annex E). They are
royalty-free **and reciprocal**: an implementer who wants the benefit must agree to license its own necessary claims to
others on the same terms. By implementing I3C Basic you take on those terms. They do not cover every possible patent
holder. Get the specification from mipi.org, read the annex and make your own assessment.

## 2. What is implemented
| Function | Controller | Target |
|---|---|---|
| SDR private write and read, START / repeated START / STOP | yes | yes |
| Open-drain to push-pull hand-over, parity and T-bit (either side can end a read) | yes | yes |
| Dynamic addresses: ENTDAA, SETDASA, SETAASA, SETNEWDA, RSTDAA | yes | yes |
| Common command codes (below) | any code, broadcast or direct | listed set |
| In-Band Interrupt, arbitration and priority | accept or refuse, up to `IBI_MAX` bytes | request with one Mandatory Data Byte |
| HDR Exit Pattern (recovery) | generates | detects |
| Target Reset Pattern and RSTACT | generates | detects, with escalation |
| Error handling | recovery when 7'h7E is not acknowledged (CE2) | TE0 to TE5, stalled-clock release |

**Target command codes:** ENEC, DISEC, ENTAS0-3, RSTDAA, ENTDAA, SETMWL, SETMRL, ENTHDR0-7 (ignores the bus until the
HDR Exit Pattern), SETAASA, RSTACT (broadcast), and direct ENEC, DISEC, ENTAS0-3, SETDASA, SETNEWDA, SETMWL, SETMRL,
GETMWL, GETMRL, GETPID, GETBCR, GETDCR, GETSTATUS, GETCAPS, RSTACT (write 0x00-0x02, read 0x81-0x82). Others are not
acknowledged (direct) or ignored (broadcast).

## 3. Not implemented
* Any HDR data mode.
* Hot-Join (the controller refuses the request, the target never sends it).
* Secondary controller / controller role hand-over, group addresses, virtual targets, timing control, multi-lane.
* Legacy I2C transfers: the controller cannot read or write I2C devices, and the target has no I2C mode or 50 ns
  spike filter. I2C devices may share the bus (see section 4), but something else has to talk to them.
* The optional 60 us bus-high recovery from TE0 and TE1: only the HDR Exit Pattern recovers.
* Stalled-clock release outside read data (an SCL stop during an ACK bit is not timed out).
* GETMXDS (so no maximum-data-speed limitation can be advertised), GETSTATUS and GETCAPS format 2, XTIME codes.
* Controller error types CE0 and CE1 (a short GET reply is only visible in `rcount`; transmitted bits are not monitored);
  target error type TE6.
* In-Band Interrupt payload after the Mandatory Data Byte (target side).
* Controller clock-stall limits: it holds SCL low for as long as `wvalid` or `daa_addr_valid` is missing.

## 4. Clocks and speed
| | requirement |
|---|---|
| Controller `clk` | at least 8 x `SCL_HZ`. SCL period = `ceil(CLK_HZ / SCL_HZ)` cycles, so it is never faster than asked |
| 12.5 MHz SCL | for example 100 MHz (8 cycles) or 300 MHz (24 cycles) |
| 12.9 MHz SCL | `CLK_HZ` = 103.2 MHz (8 cycles). At 100 MHz or 300 MHz the request rounds down to 12.5 MHz |
| Target `clk` | unrelated to the controller's. It answers an SCL edge in up to 3 cycles |

12.5 MHz is the specification's maximum **sustained** clock; 12.9 MHz is its allowance for short jitter or skew. Use
12.5 MHz in a product. The testbench runs the controller at 12.9 MHz to show margin.

**Target data turnaround (tSCO).** The specification expects a target that needs more than 20 ns to say so and to support
GETMXDS, which this core does not. 3 cycles plus your pad delays must therefore fit in 20 ns: use about **200 MHz or
more** (300 MHz gives 10 ns plus pads). The target simulates correctly at 111 MHz, but that is not compliant timing.

Controller timing with default parameters: open-drain low 220 ns or more, first broadcast address after reset with a
200 ns SCL high, 40 ns after START, 500 ns bus free after STOP.

**Pull-up and High-Keeper.** SDA needs a High-Keeper (a weak pull-up that only holds the line) and a stronger
open-drain pull-up, switched on while `od_pullup_en` is high. Both are outside the core: choose them from the
specification's values and your bus capacitance. SCL is always driven push-pull by the controller.

**Sharing the bus with I2C devices.** Only I2C targets with a true 50 ns spike filter and no clock stretching. Keep
`SCL_HZ` at 11.2 MHz or more, so that SCL High stays within 45 ns and the filters hide the I3C clock: the controller
makes a 50 % duty cycle, so a slower `SCL_HZ` lets I2C devices see I3C traffic. Do not assign a dynamic address equal
to an I2C static address.

## 5. Parameters
### i3c_controller
| Name | Default | Description |
|---|---|---|
| `TARGET` | "FPGA" | "FPGA" or "ASIC" (selects the synchroniser style) |
| `CLK_HZ` | 100000000 | frequency of `clk` |
| `SCL_HZ` | 12500000 | push-pull SCL upper limit |
| `IBI_MAX` | 1 | most bytes read after an accepted interrupt |

### i3c_target
| Name | Default | Description |
|---|---|---|
| `TARGET` | "FPGA" | "FPGA" or "ASIC" |
| `PID` | 48'h1 | Provisioned ID. **Set a unique value**, built as the specification describes |
| `BCR`, `DCR` | 8'h06, 8'h00 | characteristics registers (06 = interrupt capable, with data byte) |
| `STATIC_ADDR` | 0 | static address for SETDASA / SETAASA; 0 = none |
| `MWL_DEFAULT`, `MRL_DEFAULT` | 256 | maximum write and read length after reset |
| `AVAL_CYCLES` | 300 | bus-available time (1 us) in `clk` cycles: **set it from your clock** |
| `STALL_CYCLES` | 45000 | SCL stopped this long during read data releases SDA (150 us at 300 MHz): **set it from your clock** |

## 6. Ports
Pads: `assign SDA = sda_oe ? sda_o : 1'bz;` and, for the controller, `assign SCL = scl_o;`. SDA needs the bus pull-up;
`od_pullup_en` can switch a stronger one during open-drain phases. Both modules use a synchronous, active-high `rst`.

### i3c_controller
| Port | Dir | Width | Description |
|---|---|---|---|
| `cmd_valid`, `cmd_ready` | in, out | 1 | a command is taken when both are high |
| `cmd_type` | in | 3 | 0 private, 1 CCC, 2 ENTDAA, 3 HDR Exit Pattern, 4 Target Reset Pattern |
| `cmd_rnw`, `cmd_addr` | in | 1, 7 | direction and target address (private and direct CCC) |
| `cmd_ccc` | in | 8 | command code; bit 7 set = direct |
| `cmd_def_en`, `cmd_def` | in | 1, 8 | optional defining byte |
| `cmd_len` | in | 8 | bytes to write, or the most to read (1 or more) |
| `cmd_stop` | in | 1 | 1 ends with STOP; 0 keeps the frame, the next command starts with repeated START |
| `wvalid`, `wdata`, `wready` | in, in, out | 1, 8, 1 | write data; `wready` pulses when the byte is taken |
| `rvalid`, `rdata` | out | 1, 8 | read data (no back-pressure) |
| `done`, `nack`, `rcount` | out | 1, 1, 8 | end of command and its result |
| `daa_id_valid`, `daa_id` | out | 1, 64 | ENTDAA found a target: {PID, BCR, DCR} |
| `daa_addr_valid`, `daa_addr` | in | 1, 7 | answer with the address to assign |
| `daa_reject` | out | 1 | the target did not accept the address |
| `ibi_addr` | out | 7 | interrupting address |
| `ibi_accept`, `ibi_has_data` | in | 1 | policy for `ibi_addr` (the target's BCR bit 2 for `ibi_has_data`) |
| `ibi_valid`, `ibi_data_valid`, `ibi_data` | out | 1, 1, 8 | accepted interrupt and its data |

### i3c_target
| Port | Dir | Width | Description |
|---|---|---|---|
| `dyn_addr`, `dyn_valid` | out | 7, 1 | assigned dynamic address |
| `activity` | out | 2 | last ENTASx state |
| `rx_valid`, `rx_data` | out | 1, 8 | private write bytes; bytes beyond MWL are dropped |
| `tx_valid`, `tx_data`, `tx_last`, `tx_ready` | in, in, in, out | 1, 8, 1, 1 | read data, present before the read; no data = read not acknowledged |
| `ibi_req`, `ibi_mdb` | in | 1, 8 | request an interrupt; hold until `ibi_done` |
| `ibi_done`, `ibi_nack` | out | 1 | delivered / refused (it retries) |
| `pending_irq`, `vendor_status` | in | 4, 8 | returned by GETSTATUS |
| `protocol_err` | out | 1 | pulse on a detected bus error |
| `periph_reset`, `whole_reset` | out | 1 | Target Reset Pattern result. `whole_reset` also clears this core; `periph_reset` is yours to act on |

`tx_ready` pulses as a byte starts to be sent. Keep `tx_data` for the next byte ready by the following byte time; if data
runs out after a byte was marked "more follows", the target sends one 0x00 as the last byte.

## 7. Using it
1. After reset send an HDR Exit Pattern (`cmd_type` 3), then RSTDAA (`cmd_type` 1, `cmd_ccc` 0x06).
2. Targets with a static address: SETDASA (`cmd_ccc` 0x87, `cmd_addr` = static, one data byte = address << 1).
3. ENTDAA (`cmd_type` 2): for every `daa_id_valid` supply an address. Lower addresses get higher interrupt priority.
   Avoid the addresses the specification reserves (0x00-0x02, 0x3E, 0x5E, 0x6E, 0x76, 0x78-0x7F).
4. Private transfers: `cmd_type` 0.
5. Target reset: send RSTACT (`cmd_ccc` 0x2A, `cmd_def_en` 1, `cmd_len` 0, `cmd_stop` 0), then `cmd_type` 4.

## 8. Verification
`python scripts/run_tests.py i3c_basic` (and `--target ASIC`) runs three testbenches.

| Testbench | What it covers | Checks |
|---|---|---:|
| `tb_i3c_basic` | One controller and two targets on three unrelated clocks (103.2, 137 and 111 MHz) on one resolved SDA wire: address assignment and arbitration, private transfers, reads ended by either side, command codes, interrupts (priority, refusal, disable), HDR mode recovery (including the controller's CE2 path), a write parity error, reset patterns, escalation, broadcast and direct RSTACT, measured SCL timing | 62 |
| `tb_i3c_errors` | Target errors TE0 to TE5 with their recovery, stalled-clock release with SCL low and high, `daa_reject` with retry, and interrupt data with `IBI_MAX` = 4 ended by either side | 36 |
| `tb_i3c_topology` | A populated bus: four I3C targets (150 to 250 MHz clocks, 1 to 4 ns trace delays), two model I2C targets with 50 ns spike filters, a model I2C controller taking turns, a target that joins late, 120 random transfers with interrupts, refused Hot-Join and controller-role requests, and the open-drain, push-pull and High-Keeper checks below | 31 |

All three monitor SDA for bus contention. `tb_i3c_errors` sends the faults from a hand-driven bus model, and the long
interrupt payload comes from a model target, because `i3c_target` sends only the Mandatory Data Byte.

**Electrical behaviour in `tb_i3c_topology`.** SDA is modelled with a switched open-drain pull-up (100 ns rise) and a
High-Keeper (1000 ns rise). At every sampled bit it checks that in open-drain phases nobody drives High, the line has
settled and SCL was low for 200 ns or more; that push-pull phases have exactly one driver; and that the first address
after reset has a 200 ns SCL High. With the switched pull-up removed the model reports failures, as it should. These
are logic checks with assumed rise times, not an analogue simulation.

**Not possible to test, because the core does not do it:** Hot-Join (only the refusal is tested), a second active
controller or controller-role hand-over (only the refusal is tested; the I2C controller takes the bus while this
controller is held in reset, which is not a hand-over), and I2C transfers from this controller.

**Not verified:** the testbenches, the bus models and both cores were written by the same author from one reading of the
specification, so they prove agreement with that reading, not interoperation with other devices. No third-party
verification IP, conformance test suite or hardware test has been run. Real rise times, pull-up and keeper values, bus capacitance, pad delays
and hold times at the pins are not modelled.

<!-- perf:begin -->
## Performance

Measured with Vivado 2026.2, out-of-context, post-route, on xcau10p-ffvb676-2-e (Artix UltraScale+, speed grade -2), default parameters, 300 MHz constraint. The figure and the first table are the controller, `i3c_controller`.

![Performance of i3c_basic](fig_performance.svg)

| LUT | FF | DSP | BRAM | WNS (ns) | Est. Fmax |
|---:|---:|---:|---:|---:|---:|
| 324 | 212 | 0 | 0 | +0.990 | 427 MHz |

Timing is **met** at 300 MHz. Numbers change with the parameters, the part and the tool version; re-run `vivado/synth_ooc.tcl` for your configuration.

### Simulated waveform

Taken from this core's own testbench (Icarus Verilog), busiest 36-clock window:

![Waveform of i3c_basic](fig_waveform.svg)

### Other modules of this core

| Module | LUT | FF | DSP | BRAM | WNS (ns) | Est. Fmax |
|---|---:|---:|---:|---:|---:|---:|
| `i3c_target` | 329 | 190 | 0 | 0 | +1.393 | 515 MHz |

<!-- perf:end -->
