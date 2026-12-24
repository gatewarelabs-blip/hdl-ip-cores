# spi_slave - User Guide (basic edition)

## 1. Overview
Run-time configurable SPI slave: the counterpart of `spi_master`. Supports all four SPI modes, word lengths 2 to DW (up to 32 bits), MSB- or LSB-first, and several words per chip-select frame (bursts). The whole design runs in the system clock domain: `sclk`, `mosi` and `cs_n` are synchronised and sclk edges are detected, so there are no gated or inverted clocks and no clock-domain-crossing hazards (clean for FPGA and ASIC flows).

## 2. Parameters
| Name | Default | Meaning |
|---|---|---|
| DW | 32 | Maximum word width (<= 32) |

## 3. Ports
| Port | Dir | Description |
|---|---|---|
| `clk`, `rst` | in | System clock, synchronous reset |
| `cfg_cpol`, `cfg_cpha` | in | SPI mode. Change only while `cs_n` is high |
| `cfg_bits[5:0]` | in | Word length 2 .. DW |
| `cfg_lsb_first` | in | 1 = LSB first |
| `sclk`, `mosi`, `cs_n` | in | SPI pins from the master |
| `miso`, `miso_oe` | out | Data out and output enable: pad = `miso_oe ? miso : 1'bz` |
| `tx_data[DW-1:0]` | in | Word to send. Captured at the start of every word; update it after `rx_valid` for the next word |
| `rx_valid`, `rx_data` | out | One pulse per received word, right-justified |

## 4. Timing rules
- `sclk` must be slower than `clk`/8. Verified in simulation at `clk`/16 (master `cfg_div` = 8) and slower; faster ratios are not covered by the tests.
- `tx_data` capture point: CPHA = 0 when `cs_n` falls and after the last bit of the previous word; CPHA = 1 at the first sclk edge of each word. After `rx_valid`, the next `tx_data` must be ready within about half an sclk period.
- Words inside one `cs_n` frame follow each other with no extra signalling. `miso_oe` drops with `cs_n`.
- The first bit of a CPHA = 0 transfer is driven right after `cs_n` falls (3 clocks of synchroniser delay).

## 5. Verification
`tb/tb_spi_slave.v` connects `spi_master` to `spi_slave` in twelve configurations (all four modes, widths 5, 6, 8, 12, 13, 16 and 32 bits, both bit orders, dividers 8 to 12, single words and bursts of four). Both directions are checked word by word (slave received words and master received words), plus `miso_oe` while not selected. Broken versions (wrong sampling edge, wrong transmit bit order, no reload between burst words, `miso_oe` stuck) were confirmed to fail. Run: `python scripts/run_tests.py spi_slave`.

## 6. Limitations
One slave select per instance; no daisy-chain support; sclk limit above; no FIFO (a burst needs `tx_data` updated per word).

## FPGA and ASIC target
The `sclk`, `mosi` and `cs_n` synchroniser is a `cdc_sync` instance: `TARGET = "FPGA"` adds the vendor attributes and a defined power-up value, `"ASIC"` uses plain flops. Add `cdc_sync` to the file list. Everything else is identical. Run `python scripts/run_tests.py --target ASIC spi_slave` to repeat the tests in ASIC mode.

<!-- perf:begin -->
## Performance

Measured with Vivado 2026.2, out-of-context, post-route, on xcau10p-ffvb676-2-e (Artix UltraScale+, speed grade -2), default parameters, 300 MHz constraint.

![Performance of spi_slave](fig_performance.svg)

| LUT | FF | DSP | BRAM | WNS (ns) | Est. Fmax |
|---:|---:|---:|---:|---:|---:|
| 151 | 118 | 0 | 0 | +1.802 | 653 MHz |

Timing is **met** at 300 MHz. Numbers change with the parameters, the part and the tool version; re-run `vivado/synth_ooc.tcl` for your configuration.

### Simulated waveform

Taken from this core's own testbench (Icarus Verilog), busiest 36-clock window:

![Waveform of spi_slave](fig_waveform.svg)

<!-- perf:end -->
