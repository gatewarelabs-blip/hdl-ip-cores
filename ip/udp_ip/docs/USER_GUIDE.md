# udp_ip - User Guide

## 1. Overview
A compact **UDP/IPv4 stack in logic**: sends and receives UDP datagrams, answers ARP requests, resolves the destination
with ARP and replies to ping (ICMP echo). It connects to `eth_mac` or any MAC that exchanges frames without preamble and
FCS on an 8-bit AXI4-Stream. No processor or software is needed.

No standards-conformance testing and no hardware testing has been done.

## 2. Parameters
| Name | Default | Description |
|------|---------|-------------|
| `TARGET` | `"FPGA"` | `"FPGA"` marks the ping buffer as block RAM; `"ASIC"` leaves a plain memory to replace with your SRAM |
| `PING_AW` | 11 | Ping buffer of 2^`PING_AW` bytes (largest ICMP message answered) |
| `ARP_TIMEOUT` | 125000000 | Clocks to wait for one ARP reply (1 s at 125 MHz) |
| `ARP_TRIES` | 3 | ARP requests before a datagram is dropped |
| `ARP_STRICT` | 1 | Learn only from replies that were asked for |

## 3. Ports
| Port | Description |
|------|-------------|
| `clk`, `rst` | One clock, synchronous reset (high) |
| `local_mac`, `local_ip` | This node's addresses (usually constants) |
| `rx_tdata/tvalid/tlast/tuser` | Frames from the MAC |
| `tx_tdata/tvalid/tready/tlast/tuser` | Frames to the MAC |
| `s_udp_tdata/tvalid/tready/tlast` | Payload to send |
| `s_udp_dst_ip`, `s_udp_src_port`, `s_udp_dst_port`, `s_udp_len` | Held with the first byte until the datagram ends; `len` 1 to 1472 |
| `udp_tx_drop` | Pulse: the datagram was discarded (bad length or no ARP reply) |
| `m_udp_tdata/tvalid/tlast/tuser` | Received payload (no back-pressure) |
| `m_udp_src_ip`, `m_udp_src_port`, `m_udp_dst_port`, `m_udp_len` | Set as a datagram starts, held until the next one |
| `rx_st_valid`, `rx_st_code`, `arp_rejected`, `ip_conflict` | Status, see section 5 |

## 4. Behaviour
**Transmit** is cut-through: the headers go out, then your bytes pass straight to the MAC. Once a frame has started,
keep `s_udp_tvalid` high until `s_udp_tlast`; a gap makes `eth_mac` abort the frame. `s_udp_len` must equal the number
of bytes you send. The UDP checksum is sent as 0, which IPv4 allows.

**Address resolution:** one cache entry. If the destination is not in it, the core sends an ARP request and holds
`s_udp_tready` low until the reply arrives or all tries time out. The entry does not expire; see the ARP guard below.
`255.255.255.255` is sent as an Ethernet broadcast. There is **no gateway**: destinations must
be on the local network.

**Receive:** datagrams to `local_ip` or `255.255.255.255` are delivered for every destination port. Frames with a wrong
IP header checksum, IP options or fragments are dropped. The UDP checksum is **not checked**. If the MAC flags the frame
bad, `m_udp_tuser` is set with `m_udp_tlast`; discard that datagram. A datagram with no payload produces no output.

**Ping:** an echo request to this node is stored and answered. One request is held at a time; others arriving meanwhile
are ignored.

## 5. Receive verdicts and ARP guard
`rx_st_valid` pulses once per received frame with `rx_st_code`:

| Code | Meaning |
|---|---|
| 0 | UDP datagram delivered (an empty one produces no data) |
| 1 | ARP packet for this node, passed to address resolution |
| 2 | ping request accepted, will be answered |
| 3 | flagged bad by the MAC |
| 4 | not addressed to this node |
| 5 | other EtherType |
| 6 | bad IPv4 header (version, options, length, checksum) |
| 7 | IP fragment |
| 8 | unsupported protocol or message |
| 11 | ping not taken (buffer busy, too long) |
| 12 | truncated or inconsistent length |

`arp_rejected` pulses when an ARP claim is refused and `ip_conflict` when another MAC uses `local_ip`.
Parameter `ARP_STRICT` (default 1) selects the guard; 0 learns from any ARP packet addressed to this node.
In strict mode a host that asked for your address is still looked up before the first datagram is sent to it.
See [DESIGN_NOTES.md](DESIGN_NOTES.md).

## 6. Connecting to eth_mac
`eth_mac` delivers frames in its receive clock domain, and this core has one clock. Put an asynchronous FIFO
(data, `tlast`, `tuser`) between `eth_mac.m_*` and `rx_*`, then wire `tx_*` directly to `eth_mac.s_*` on the same clock.
`tb/tb_udp_mac.v` shows the wiring (with a single clock).

## 7. Verification
`python scripts/run_tests.py udp_ip` (add `--target ASIC` for ASIC mode).

* `tb/tb_udp_ip.v`: a simulated host; every transmitted frame is compared byte for byte with frames and checksums built
  in Python (`tb/gen_ref.py`), with random MAC back-pressure. Covers ARP, ping, receive sizes 1 to 1472, bad and foreign
  frames, unknown host, ARP timeout, ARP spoofing attempts, an address conflict and 600 damaged frames.
* `tb/tb_udp_mac.v`: two nodes with `eth_mac` over GMII, datagrams echoed.
* `tb/tb_udp_perf.v`: back-to-back 1472-byte datagrams; prints the figures below.

## 8. Limitations
IPv4 only. No gateway or subnet mask, no VLAN, no fragmentation, no IP options, no DHCP, no TCP, no multicast, no
statistics counters, no received-UDP-checksum check, no transmit buffering.

<!-- sim-perf:begin -->
## Simulated performance

Icarus Verilog, 125 MHz clock, `tb/tb_udp_perf.v` (two nodes, 1472-byte datagrams).

| Figure | Value |
|---|---|
| First application byte to first GMII byte | 2 clocks |
| First application byte to first byte delivered at the peer | 61 clocks |
| Frame period, back to back | 1538 clocks |
| UDP payload rate | 957.1 Mbit/s |

![Waveform](fig_waveform.svg)
<!-- sim-perf:end -->

<!-- perf:begin -->
## Performance

Measured with Vivado 2026.2, out-of-context, post-route, on xcau10p-ffvb676-2-e (Artix UltraScale+, speed grade -2), default parameters, 300 MHz constraint.

![Performance of udp_ip](fig_performance.svg)

| LUT | FF | DSP | BRAM | WNS (ns) | Est. Fmax |
|---:|---:|---:|---:|---:|---:|
| 1121 | 1195 | 0 | 0.5 | +0.256 | 325 MHz |

Timing is **met** at 300 MHz. Numbers change with the parameters, the part and the tool version; re-run `vivado/synth_ooc.tcl` for your configuration.

### Simulated waveform

Taken from this core's own testbench (Icarus Verilog), busiest 36-clock window:

![Waveform of udp_ip](fig_waveform.svg)

<!-- perf:end -->
