# eth_mac (basic) - Design Notes

## Aim
Many MAC cores tell you that a good frame arrived. When nothing arrives, you are left with a logic analyser. This core
is built to answer "what did the PHY give me, and why did I not get it?".

## What is different
**1. One verdict for every carrier burst.** Each time `rx_dv` is asserted and released, `rx_st_valid` pulses once with
one code: 0 good, 1 no start delimiter, 2 runt (under 64 bytes), 3 `rx_er`, 4 FCS, 5 too long.
When several faults apply, the first of: no SFD, runt, `rx_er`, FCS, too long.

**2. Wire telemetry with each verdict.** `rx_st_len` (bytes after the SFD), `rx_st_preamble` (preamble bytes before the
SFD) and `rx_st_gap` (idle byte times before the burst). These show a PHY or a link partner that shortens preambles or
gaps.

## Comparison (from the source files and READMEs listed, read in December 2026)
| | this core | verilog-ethernet 1G MAC | LiteEth MAC |
|---|---|---|---|
| Receive status | one code per burst | `error_bad_frame`, `error_bad_fcs` pulses; MAC-control and pause statistics | counters for preamble errors, CRC errors, store-and-forward drops |
| Burst without SFD | reported (code 1) | not reported in `axis_gmii_rx.v` | not determined (file not read) |
| Runt | reported (code 2) | no receive length check in `axis_gmii_rx.v` | padding checker error not connected to a counter in `core.py` |
| Preamble length, receive gap | reported | not reported | not found in `core.py` (preamble and gap files not all read) |
| Speeds | 10/100/1000 | 10M to 10G and above in the wider project | several, including 1G |

The Taxi library (successor of verilog-ethernet) lists MAC statistics, PFC, PTP and 10G/25G and faster; its README does
not mention per-frame drop reasons, and its receive RTL was not read. Commercial MACs provide statistics counters; their
documentation was not examined. So the claim here is narrow: **these two features were not found in the open sources
read**, not that no core anywhere has them. Those projects are far more mature and cover speeds this core does not.

## What is measured
* `tb/tb_eth_mac_verdict.v`: 600 random bursts (300 GMII, 300 MII) of every verdict kind, with random preamble length
  (1 to 7) and gap (5 to 40). Result: 600 records for 600 bursts, each with the expected code, length, preamble count and
  gap (the first gap of each mode is not checked). Frames and FCS come from Python.
* Area and timing: see the Performance section of the user guide. The cost of these features alone has not been
  measured separately.
* Not measured: behaviour with a real PHY, false-carrier signalling on `rx_er` without `rx_dv` (not reported), and bursts
  with less than one idle cycle between them.

## Patents and originality
The RTL was written for this library; no third-party RTL was copied. The other projects' files were read only to
describe their behaviour. A few web searches for related patents were made. **That is not a freedom-to-operate
search or legal advice.**

A search result showed a Juniper application on exporting dropped packets with exception codes
([US2021/0328939](https://www.freepatentsonline.com/y2021/0328939.html)). A local status output is a different thing,
and status counters are long established, but its claims were not analysed.

## Sources
* [verilog-ethernet](https://github.com/alexforencich/verilog-ethernet): [axis_gmii_rx.v](https://raw.githubusercontent.com/alexforencich/verilog-ethernet/master/rtl/axis_gmii_rx.v), [eth_mac_1g.v](https://raw.githubusercontent.com/alexforencich/verilog-ethernet/master/rtl/eth_mac_1g.v)
* LiteEth: [mac/core.py](https://raw.githubusercontent.com/enjoy-digital/liteeth/master/liteeth/mac/core.py), [mac/crc.py](https://raw.githubusercontent.com/enjoy-digital/liteeth/master/liteeth/mac/crc.py)
* [Taxi README](https://raw.githubusercontent.com/fpganinja/taxi/master/README.md)
* Fibich et al., "Open-Source Ethernet MAC IP Cores for FPGAs" (2023), appeared in searches but could not be fetched, so
  none of its figures are used.
