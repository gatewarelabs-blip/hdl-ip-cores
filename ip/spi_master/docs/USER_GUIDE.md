# spi_master - User Guide

## 1. Overview
SPI master for one word per transfer. **Clock rate, mode (CPOL/CPHA), word length (2..DW bits), bit order and
chip-select behaviour are all run-time inputs**, latched per word - so one core can talk to several slaves with
different settings on the same bus (use separate `cs_n` decoding outside).

## 2. Parameters
| Name | Default | Description |
|------|---------|-------------|
| `DW` | 32 | **Maximum** word width (<= 32); width of `s_data` / `m_data` |

## 3. Run-time configuration (sampled when a word is accepted)
| Port | Width | Description |
|------|-------|-------------|
| `cfg_div` | 16 | `sclk = clk / (2 * cfg_div)`, **>= 2** |
| `cfg_cpol` | 1 | Idle level of `sclk` |
| `cfg_cpha` | 1 | 0: sample on leading edge, shift on trailing; 1: shift on leading, sample on trailing |
| `cfg_bits` | 6 | Word length, 2 .. `DW` |
| `cfg_lsb_first` | 1 | 1 = LSB first, 0 = MSB first |
| `s_cs_keep` | 1 | Per word: 1 = keep `cs_n` low after this word so the next accepted word continues the same chip-select frame (bursts, e.g. command + data) |

## 4. Ports
| Port | Dir | Width | Description |
|------|-----|-------|-------------|
| `clk`, `rst` | in | 1 | Clock, synchronous reset (high) |
| `s_valid` | in | 1 | Start a transfer |
| `s_data` | in | `DW` | Word to shift out (right-justified in the low `cfg_bits` bits) |
| `s_ready` | out | 1 | Idle; transfer accepted when `s_valid & s_ready` |
| `m_valid` | out | 1 | 1-cycle pulse: transfer finished |
| `m_data` | out | `DW` | Word shifted in from `miso`, right-justified (valid with `m_valid`) |
| `sclk`, `mosi`, `cs_n` | out | 1 | SPI pins |
| `miso` | in | 1 | Serial data from slave (registered once internally) |

## 5. Waveform (mode 0, 4 bits, MSB first)
```
cs_n  --\_____________________/--
sclk  ____/-\_/-\_/-\_/-\_______         first edge cfg_div clocks after cs_n falls
mosi  ==< b3 >< b2 >< b1 >< b0 >==
miso  ==< sampled on each rising edge >==
```
`sclk` returns to the `cfg_cpol` level before `cs_n` rises; with `s_cs_keep = 1` neither `cs_n` nor the idle level
changes between the words of a burst.

## 6. Typical use
```verilog
spi_master #(.DW(32)) u_spi (.clk(clk), .rst(rst),
    .cfg_div(16'd25), .cfg_cpol(1'b0), .cfg_cpha(1'b1), .cfg_bits(6'd24), .cfg_lsb_first(1'b0),
    .s_valid(go), .s_data(word), .s_cs_keep(1'b0), .s_ready(rdy),
    .m_valid(done), .m_data(rx), .sclk(sclk), .mosi(mosi), .cs_n(cs_n), .miso(miso));
```
For several slaves, AND/decode `cs_n` with a slave-select register in the top level and change `cfg_*` together with
the select. 100 MHz clock, `cfg_div = 25` -> 2 MHz SPI clock.

## 7. Timing
| Item | Value |
|------|-------|
| Transfer time | `(2 * cfg_bits + 2) * cfg_div` clocks (incl. lead-in/tail) |
| Max `sclk` | `clk / 4` |

## 8. Verification
`tb/tb_spi_master.v` loops `mosi` back into `miso` for **nine run-time configurations on the same RTL** (all four
modes, dividers 2..7, word lengths 2/5/8/12/16/24/32, both bit orders, two burst configurations with
`s_cs_keep`). It checks the received word, the idle `sclk` level, exactly `2 * cfg_bits` clock edges per word and the
number of chip-select assertions.

## 9. Limitations
Single data line (no dual/quad), `cfg_div >= 2` (so `sclk <= clk/4`), loopback-verified only (no vendor-model
slave); `miso` is sampled one clock after the sampling edge (fine up to sclk about `clk/4` with typical pad delays,
check your timing for faster / longer paths).

## Counterpart
Counterpart: `spi_slave` (all four modes, bursts, run-time configuration).

## FPGA and ASIC target
Every module has a `TARGET` parameter (`"FPGA"` by default, or `"ASIC"`). It is passed down to sub-modules. For this core the logic is the same for both targets: the RTL is plain synchronous Verilog with no vendor primitives, no latches and no `initial` blocks. Run `python scripts/run_tests.py --target ASIC spi_master` to repeat the tests in ASIC mode.

<!-- perf:begin -->
## Performance

Measured with Vivado 2026.2, out-of-context, post-route, on xcau10p-ffvb676-2-e (Artix UltraScale+, speed grade -2), default parameters, 300 MHz constraint.

![Performance of spi_master](fig_performance.svg)

| LUT | FF | DSP | BRAM | WNS (ns) | Est. Fmax |
|---:|---:|---:|---:|---:|---:|
| 394 | 152 | 0 | 0 | +1.347 | 503 MHz |

Timing is **met** at 300 MHz. Numbers change with the parameters, the part and the tool version; re-run `vivado/synth_ooc.tcl` for your configuration.

### Simulated waveform

Taken from this core's own testbench (Icarus Verilog), busiest 36-clock window:

![Waveform of spi_master](fig_waveform.svg)

<!-- perf:end -->
