# i2c_master - User Guide

## 1. Overview
Byte-oriented single-master I2C controller (standard/fast/fast-plus by the **run-time** input `cfg_prescale`) with repeated
start, clock stretching and open-drain outputs. A host (CPU, state machine, AXI wrapper) issues one *command* per
byte; each command can include a START and/or STOP.

## 2. Parameters
None - the core has no compile-time parameters.

## 2a. Run-time configuration
| Port | Width | Description |
|------|-------|-------------|
| `cfg_prescale` | 16 | SCL frequency = `f_clk / (4 * cfg_prescale)`, **>= 4**. 100 MHz: 125 -> 200 kHz, 250 -> 100 kHz, 63 -> ~400 kHz, 25 -> 1 MHz. Latched when a command is accepted, so the speed can change from command to command (e.g. slow for a legacy device, fast for others). |

## 3. Ports
| Port | Dir | Width | Description |
|------|-----|-------|-------------|
| `clk`, `rst` | in | 1 | Clock, synchronous reset |
| `cmd_valid` / `cmd_ready` | in/out | 1 | Command handshake; `cmd_ready` high when idle |
| `cmd_start` | in | 1 | Issue START (or repeated START) first |
| `cmd_write` | in | 1 | Send `cmd_data`, then read the slave's ACK |
| `cmd_read` | in | 1 | Receive a byte; then send ACK or NACK |
| `cmd_stop` | in | 1 | Issue STOP at the end |
| `cmd_nack` | in | 1 | With `cmd_read`: 1 = NACK (use on the last byte), 0 = ACK |
| `cmd_data` | in | 8 | Byte to write |
| `rsp_valid` | out | 1 | 1-cycle pulse: command finished |
| `rsp_data` | out | 8 | Received byte (read commands) |
| `rsp_nack` | out | 1 | After a write: 1 = slave did **not** acknowledge |
| `scl_i`, `sda_i` | in | 1 | Pad inputs (double-registered internally) |
| `scl_low`, `sda_low` | out | 1 | 1 = pull the line low, 0 = release (open drain) |

Flag combinations: write and read together are not allowed. A command with no flags returns immediately.

## 4. Open-drain pad connection
```verilog
assign scl = scl_low ? 1'b0 : 1'bz;      // or IOBUF with T = ~scl_low, I = 0
assign sda = sda_low ? 1'b0 : 1'bz;
assign scl_i = scl;  assign sda_i = sda;  // external pull-ups (1.5-4.7 kOhm) required
```
(Xilinx: `IOBUF #(.DRIVE(8),.SLEW("SLOW"))` plus `PULLUP` in the XDC: `set_property PULLUP true [get_ports sda]` only for
weak testing.)

## 5. Typical sequences
Write 2 bytes to register (device 0x50):
```
cmd(start, write, data=0xA0)            // address + W ; check rsp_nack == 0
cmd(write, data=reg_addr)
cmd(write, stop, data=value)
```
Read 3 bytes (repeated start after register pointer write):
```
cmd(start, write, data=0xA0); cmd(write, data=reg_addr);
cmd(start, write, data=0xA1);            // repeated start + address + R
cmd(read);  cmd(read);  cmd(read, stop, nack=1)
```

## 6. Timing
Four equal phases per bit: SDA set-up, SCL high (waits while a slave stretches the clock), sample (end of SCL high),
SCL low. START/STOP are generated in the same phase grid, so the minimum set-up/hold times scale with `cfg_prescale`:
choose it so that one phase (= `cfg_prescale` clocks) exceeds the I2C tSU;STA/tHD;STA/tSU;STO values of the
target mode. Between commands SCL is held low (bus claimed) until a STOP is issued.

## 7. Verification
`tb/tb_i2c_master.v` contains a behavioural slave (address 0x50, 256-byte auto-increment memory, ACK/NACK, data
transmit, clock stretching on demand) on a wired-AND bus. Tests: 3-byte write/readback, wrong address returning
NACK, repeated-start read, writes/reads with the slave stretching SCL, **run-time speed changes (prescale 4, 6 and 20 on the same RTL)**, and bus idle (both lines released) at the end.

## 8. Limitations
Single master (no arbitration-lost detection); 7-bit addressing handled by the host in the first byte (10-bit works by
sending two bytes); no SMBus timeout. SCL stretching is detected only while SCL is released high.

## Counterpart
Counterpart: `i2c_slave` (address match, read / write, clock stretching).

## FPGA and ASIC target
The SCL/SDA input synchroniser is a `cdc_sync` instance: `TARGET = "FPGA"` adds the vendor attributes and a defined power-up value, `"ASIC"` uses plain flops. Add `cdc_sync` to the file list. Everything else is identical. Run `python scripts/run_tests.py --target ASIC i2c_master` to repeat the tests in ASIC mode.

<!-- perf:begin -->
## Performance

Measured with Vivado 2026.2, out-of-context, post-route, on xcau10p-ffvb676-2-e (Artix UltraScale+, speed grade -2), default parameters, 300 MHz constraint.

![Performance of i2c_master](fig_performance.svg)

| LUT | FF | DSP | BRAM | WNS (ns) | Est. Fmax |
|---:|---:|---:|---:|---:|---:|
| 59 | 76 | 0 | 0 | +1.775 | 642 MHz |

Timing is **met** at 300 MHz. Numbers change with the parameters, the part and the tool version; re-run `vivado/synth_ooc.tcl` for your configuration.

### Simulated waveform

Taken from this core's own testbench (Icarus Verilog), busiest 36-clock window:

![Waveform of i2c_master](fig_waveform.svg)

<!-- perf:end -->
