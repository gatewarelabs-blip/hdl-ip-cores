# uart (uart_tx / uart_rx) - User Guide

## 1. Overview
Two small, independent modules - transmitter and receiver - for asynchronous serial links. **Everything about the
frame format is a run-time input**: baud divider, 1..15 data bits, parity (none / odd / even / mark) and one or
two stop bits. One bit-time counter per direction, no separate baud generator, no 16x oversampling clock.
Frame: `start, data (LSB first), [parity], stop (1 or 2)`.

## 2. Parameters (both modules)
| Name | Default | Description |
|------|---------|-------------|
| `DATA_BITS` | 8 | **Maximum** data bits (<= 15). Width of `s_data` / `m_data`. The actual word length is `cfg_bits`. |

## 3. Run-time configuration
| Port | Width | Modules | Description |
|------|-------|---------|-------------|
| `cfg_div` | 16 | TX, RX | Clocks per bit, `f_clk / baud` (100 MHz / 115200 = 868). TX >= 1, RX >= 2. |
| `cfg_bits` | 4 | TX, RX | Data bits per frame, 1 .. `DATA_BITS` |
| `cfg_parity` | 2 | TX, RX | 0 none, 1 odd, 2 even, 3 mark (parity bit forced to 1) |
| `cfg_stop2` | 1 | TX | 1 = two stop bits (RX validates the first stop bit only; a second one is just idle) |

The configuration is **sampled when a frame starts** (TX: when the byte is accepted; RX: at the start-bit edge), so
it may change between frames without any reset - useful for auto-baud, multi-protocol bridges (e.g. 7E1 <-> 8N1).
Baud error = rounding error of `f_clk/cfg_div`; keep the TX+RX total below about 3 % at 8N1.

## 4. uart_tx ports
| Port | Dir | Width | Description |
|------|-----|-------|-------------|
| `clk`, `rst` | in | 1 | Clock, synchronous reset (high) |
| `s_data` | in | `DATA_BITS` | Word to send (right-justified, low `cfg_bits` bits used) |
| `s_valid` | in | 1 | Word valid |
| `s_ready` | out | 1 | Idle - a word is accepted when `s_valid & s_ready` |
| `txd` | out | 1 | Serial line (idle high) |

Back-to-back words are supported (the next start bit follows the last stop bit immediately).

## 5. uart_rx ports
| Port | Dir | Width | Description |
|------|-----|-------|-------------|
| `clk`, `rst` | in | 1 | Clock, synchronous reset |
| `rxd` | in | 1 | Serial input (asynchronous; double-registered, `ASYNC_REG`) |
| `m_data` | out | `DATA_BITS` | Received word, right-justified |
| `m_valid` | out | 1 | **1-cycle pulse** when `m_data` and the flags are valid (no handshake - buffer in a FIFO) |
| `frame_err` | out | 1 | Stop bit was 0 |
| `parity_err` | out | 1 | Parity bit mismatch (always 0 with `cfg_parity = 0`) |

A falling edge starts a half-bit timer; if the line is still low the start bit is accepted (shorter glitches are
ignored). Every bit is then sampled at its centre; the receiver is ready for the next start bit right after the
stop bit's centre.

## 6. Typical use
```verilog
uart_tx #(.DATA_BITS(9)) u_tx (.clk(clk), .rst(rst), .cfg_div(16'd868), .cfg_bits(4'd8), .cfg_parity(2'd0),
    .cfg_stop2(1'b0), .s_data(tx_word), .s_valid(tx_go), .s_ready(tx_rdy), .txd(uart_txd));
uart_rx #(.DATA_BITS(9)) u_rx (.clk(clk), .rst(rst), .cfg_div(16'd868), .cfg_bits(4'd8), .cfg_parity(2'd0),
    .rxd(uart_rxd), .m_data(rx_word), .m_valid(rx_new), .frame_err(rx_ferr), .parity_err(rx_perr));
```
Drive the `cfg_*` ports from an `axil_regfile` for a software-programmable UART. Connect `m_valid/m_data` to a
`sync_fifo` for buffering. External transceivers are needed for RS-232 / RS-485 levels.

## 7. Timing summary
| Item | Value |
|------|-------|
| Frame length | `(1 + cfg_bits + (parity != 0) + 1 + cfg_stop2) * cfg_div` clocks |
| RX latency | frame length minus half a stop bit |
| TX latency | 1 clock from acceptance to the start bit |

## 8. Verification
`tb/tb_uart.v` loops TX into RX for **five run-time configurations on the same RTL** (8N1 div 16, 8E1 div 7, 7O2
div 10, 5M1 div 13, 9N2 div 9), 150 back-to-back words each, and checks the data, frame time, a forced bad stop
bit (`frame_err`), a forced bad parity bit (`parity_err`) and glitch rejection (a quarter-bit low pulse must not
create a frame).

## 9. Limitations
No break detection, no flow control (RTS/CTS), no FIFOs, no oversampling / noise voting (one sample per bit at its
centre). Auto-baud detection is not included but the run-time divider is what it needs.

## FPGA and ASIC target
`uart_rx` uses `cdc_sync` for its input synchroniser, so `TARGET` selects the FPGA (attributes, defined power-up) or ASIC (plain flops) version of that synchroniser. Everything else is identical. Run `python scripts/run_tests.py --target ASIC uart` to repeat the tests in ASIC mode.

<!-- perf:begin -->
## Performance

Measured with Vivado 2026.2, out-of-context, post-route, on xcau10p-ffvb676-2-e (Artix UltraScale+, speed grade -2), default parameters, 300 MHz constraint.

![Performance of uart](fig_performance.svg)

| LUT | FF | DSP | BRAM | WNS (ns) | Est. Fmax |
|---:|---:|---:|---:|---:|---:|
| 52 | 59 | 0 | 0 | +1.786 | 646 MHz |

Timing is **met** at 300 MHz. Numbers change with the parameters, the part and the tool version; re-run `vivado/synth_ooc.tcl` for your configuration.

### Simulated waveform

Taken from this core's own testbench (Icarus Verilog), busiest 36-clock window:

![Waveform of uart](fig_waveform.svg)

<!-- perf:end -->
