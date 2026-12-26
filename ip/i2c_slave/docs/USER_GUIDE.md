# i2c_slave - User Guide (basic edition)

## 1. Overview
Byte-oriented I2C slave: the counterpart of `i2c_master`. 7-bit address (run-time input), START / repeated START / STOP handling, address match and ACK, master writes (every byte ACKed), master reads (with SCL clock stretching while the next byte is not ready). It runs in the system clock domain (SCL and SDA are synchronised and edge detected, no gated clocks).

## 2. Ports
| Port | Dir | Description |
|---|---|---|
| `clk`, `rst` | in | System clock, synchronous reset |
| `cfg_addr[6:0]` | in | Slave address, can change at run time (between transactions) |
| `scl_i`, `sda_i` | in | Pad values (feed the bus back, after the open-drain driver) |
| `scl_low`, `sda_low` | out | 1 = pull the line low (open-drain: `pad = low ? 1'b0 : 1'bz`) |
| `addr_match`, `rd_n_wr` | out | Pulse when the address byte matched; `rd_n_wr` = 1 for a master read |
| `rx_valid`, `rx_data[7:0]` | out | One pulse per byte written by the master |
| `tx_valid`, `tx_data[7:0]` | in | Byte for the master to read. Keep `tx_valid` high until `tx_taken` pulses, then present the next byte |
| `tx_taken` | out | The byte was loaded into the shifter |
| `stop` | out | A STOP ended a transaction addressed to this slave |

## 3. Behaviour
- The address byte is compared with `cfg_addr`; on a mismatch the slave stays silent until the next START.
- Master write: every byte is ACKed. The user logic decides what the bytes mean (see the testbench for a register-pointer memory model).
- Master read: after the address ACK the slave needs a byte. If `tx_valid` is not yet high, SCL is stretched low until it is. After each byte the master's ACK / NACK is sampled; a NACK ends the read.
- External pull-ups are required. Requirement: `f_clk` >= 8 x `f_SCL`. Verified in simulation with the supplied master at SCL = `f_clk`/16 (its fastest, prescale 4) and slower.

## 4. Verification
`tb/tb_i2c_slave.v` runs `i2c_master` against `i2c_slave` on a wired-AND bus with a 256-byte pointer memory behind the slave: write and read back, repeated START, a foreign address (no reaction, master sees NACK), master NACK on the last read byte, clock stretching (read data offered 300 clocks late), prescale 4 / 6 / 20, a run-time address change (old address no longer answers), a 16-byte burst read and STOP counting. Broken versions (never ACK, wrong transmit bit order, no stretching, ignoring the master's NACK, no address compare) were confirmed to fail. Run: `python scripts/run_tests.py i2c_slave`.

## 5. Limitations
7-bit addressing only (no 10-bit, no general call); write bytes are always ACKed; single master bus (no arbitration); no SCL stretch timeout.

## FPGA and ASIC target
The SCL/SDA input synchroniser is a `cdc_sync` instance: `TARGET = "FPGA"` adds the vendor attributes and a defined power-up value, `"ASIC"` uses plain flops. Add `cdc_sync` to the file list. Everything else is identical. Run `python scripts/run_tests.py --target ASIC i2c_slave` to repeat the tests in ASIC mode.

<!-- perf:begin -->
## Performance

Measured with Vivado 2026.2, out-of-context, post-route, on xcau10p-ffvb676-2-e (Artix UltraScale+, speed grade -2), default parameters, 300 MHz constraint.

![Performance of i2c_slave](fig_performance.svg)

| LUT | FF | DSP | BRAM | WNS (ns) | Est. Fmax |
|---:|---:|---:|---:|---:|---:|
| 52 | 37 | 0 | 0 | +1.966 | 731 MHz |

Timing is **met** at 300 MHz. Numbers change with the parameters, the part and the tool version; re-run `vivado/synth_ooc.tcl` for your configuration.

### Simulated waveform

Taken from this core's own testbench (Icarus Verilog), busiest 36-clock window:

![Waveform of i2c_slave](fig_waveform.svg)

<!-- perf:end -->
