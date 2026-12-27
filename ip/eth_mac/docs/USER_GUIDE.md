# eth_mac - User Guide

## 1. Overview
A small **10/100/1000 Mbit/s full-duplex Ethernet MAC**: GMII or MII on the PHY side, 8-bit AXI4-Stream on the user
side. Transmit adds preamble, start-of-frame delimiter, padding and FCS and keeps the inter-frame gap. Receive strips
preamble and FCS and checks the FCS. There are no registers, no buffers and no vendor primitives.

No standards-conformance testing and no hardware testing has been done.

## 2. Parameters
| Name | Default | Description |
|------|---------|-------------|
| `TARGET` | `"FPGA"` | `"FPGA"` puts I/O-cell attributes on the GMII registers; `"ASIC"` uses plain flip-flops |
| `MAX_FRAME` | 1522 | Longest good received frame in bytes, FCS included |

## 3. Ports
| Port | Dir | Width | Description |
|------|-----|-------|-------------|
| `clk`, `rst` | in | 1 | Transmit clock and synchronous reset (high) |
| `rclk`, `rrst` | in | 1 | Receive clock from the PHY and its synchronous reset |
| `cfg_mii` | in | 1 | 0 = GMII (1000), 1 = MII (10/100). Change only while idle |
| `s_tdata/tvalid/tready/tlast/tuser` | in/out | 8/1/1/1/1 | Frame to send, destination address first, no FCS. `tuser` = spoil this frame |
| `m_tdata/tvalid/tlast/tuser` | out | 8/1/1/1 | Received frame without FCS. `tuser` with `tlast` = bad frame |
| `gmii_txd/tx_en/tx_er` | out | 8/1/1 | To the PHY (MII uses `txd[3:0]`) |
| `gmii_rxd/rx_dv/rx_er` | in | 8/1/1 | From the PHY (MII uses `rxd[3:0]`) |
| `tx_underrun` | out | 1 | Pulse: a frame was cut because `s_tvalid` dropped |

## 4. Rules for the user side
* **Transmit data must be continuous** inside a frame. If `s_tvalid` drops, the frame goes out with `tx_er` and no FCS,
  and the rest of it is discarded. Put a packet-mode FIFO in front if your source can stall.
* **Receive has no back-pressure.** Take every byte, or buffer in a FIFO.
* A bad frame is only known at its end: `m_tuser` is set with `m_tlast` for a wrong FCS, `rx_er`, a length under 64 or
  over `MAX_FRAME` bytes. Drop it downstream. Fragments of fewer than 5 bytes are ignored.
* The receive stream is in the `rclk` domain. Cross to another clock with an asynchronous FIFO (10 bits wide:
  data, `tlast`, `tuser`), for example the `async_fifo` core.
* There is no address filtering: every frame is delivered.

## 5. Clocking
| Speed | `cfg_mii` | `clk` | `rclk` |
|---|---|---|---|
| 1000 | 0 | 125 MHz from your clock generator, also forwarded to the PHY as GTX_CLK | 125 MHz from PHY RX_CLK |
| 100 | 1 | 25 MHz from PHY TX_CLK | 25 MHz from PHY RX_CLK |
| 10 | 1 | 2.5 MHz from PHY TX_CLK | 2.5 MHz from PHY RX_CLK |

For a tri-speed port, select `clk` with a glitch-free clock multiplexer outside the core, hold `rst` while switching,
and forward GTX_CLK with an output DDR cell. The speed comes from your PHY management logic; the core has no MDIO
interface. You must write the I/O timing constraints for your board.

## 6. Example
```verilog
eth_mac u_mac (
    .clk(tx_clk), .rst(tx_rst), .rclk(phy_rxc), .rrst(rx_rst), .cfg_mii(1'b0),
    .s_tdata(txf_data), .s_tvalid(txf_valid), .s_tready(txf_ready), .s_tlast(txf_last), .s_tuser(1'b0),
    .m_tdata(rx_data), .m_tvalid(rx_valid), .m_tlast(rx_last), .m_tuser(rx_bad),
    .gmii_txd(phy_txd), .gmii_tx_en(phy_tx_en), .gmii_tx_er(phy_tx_er),
    .gmii_rxd(phy_rxd), .gmii_rx_dv(phy_rx_dv), .gmii_rx_er(phy_rx_er), .tx_underrun());
```

## Receive verdicts and wire telemetry
`rx_st_valid` pulses once for every burst of `rx_dv`, in the `rclk` domain, when the burst ends (with the last data byte).
With it: `rx_st_code`, `rx_st_len` (bytes after the SFD, FCS included), `rx_st_preamble` (preamble bytes) and `rx_st_gap`
(idle byte times before the burst, saturating; meaningless for the first burst after reset).

| `rx_st_code` | Meaning |
|---|---|
| 0 | good |
| 1 | carrier with no start delimiter |
| 2 | runt: under 64 bytes |
| 3 | `rx_er` |
| 4 | FCS error |
| 5 | too long |

See [DESIGN_NOTES.md](DESIGN_NOTES.md).

## 7. Timing
| Item | Value (simulation, 1000 Mbit/s) |
|------|-------|
| `s_tvalid` to first preamble byte on GMII | 1 clock |
| First destination-address byte on GMII to `m_tvalid` | 7 clocks |
| Inter-frame gap, back-to-back frames | 12 byte times |
| Overhead per frame | 8 preamble + 4 FCS + 12 gap = 24 byte times |

## 8. Verification
`python scripts/run_tests.py eth_mac` (add `--target ASIC` after the script name for ASIC mode). `tb/tb_eth_mac.v` loops
transmit into receive in GMII and MII mode with frames of 14 to 1514 bytes. Every byte on the wire is compared with
vectors whose FCS was computed by Python's `zlib.crc32` (`tb/gen_ref.py`). It also checks the gap, a corrupted bit,
`rx_er`, abort, underrun, a runt and an oversize frame. The testbench drives both clock ports from one clock, so it
does not exercise unrelated transmit and receive clocks. `tb/tb_eth_mac_verdict.v` sends 600 random bursts and checks every verdict record.

## 9. Limitations
No half duplex (no CSMA/CD), no MDIO, no auto-negotiation, no PAUSE, no VLAN handling, no filtering, no statistics counters, no
jumbo frames by default, no RGMII, nothing at 2.5 Gbit/s or above.

## Waveform

From `tb/tb_eth_mac.v` (Icarus Verilog): the start of the first transmitted frame.

![Waveform](fig_waveform.svg)

<!-- perf:begin -->
## Performance

Measured with Vivado 2026.2, out-of-context, post-route, on xcau10p-ffvb676-2-e (Artix UltraScale+, speed grade -2), default parameters, 300 MHz constraint.

![Performance of eth_mac](fig_performance.svg)

| LUT | FF | DSP | BRAM | WNS (ns) | Est. Fmax |
|---:|---:|---:|---:|---:|---:|
| 237 | 262 | 0 | 0 | +1.049 | 438 MHz |

Timing is **met** at 300 MHz. Numbers change with the parameters, the part and the tool version; re-run `vivado/synth_ooc.tcl` for your configuration.

### Simulated waveform

Taken from this core's own testbench (Icarus Verilog), busiest 36-clock window:

![Waveform of eth_mac](fig_waveform.svg)

<!-- perf:end -->
