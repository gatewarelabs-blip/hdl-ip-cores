# udp_ip (basic) - Design Notes

## Aim
A hardware stack that drops silently and believes any ARP packet is hard to debug and easy to redirect. This core says
what it did with every frame, and is careful about who it believes.

## What is different
**1. One verdict for every received frame** (`rx_st_valid`, `rx_st_code`; table in the user guide): delivered, ARP,
ping, or the reason it was not.

**2. ARP guard** (strict mode, the default):
* an entry is created only by a reply to a request that is outstanding;
* an existing entry is never overwritten. A *request* claiming the cached IP with another MAC removes the entry, so the
  address is asked for again; a *reply* doing so is ignored. Both pulse `arp_rejected`;
* `ip_conflict` pulses when an ARP packet shows another MAC using `local_ip`.


**Limits of the guard.** ARP has no authentication. An attacker on the same network who answers faster than the real
host during a lookup still wins, and a forged request can force extra lookups. This narrows the window; it is not
security.

## Comparison (from the source files and papers listed, read in December 2026)
| | this core | verilog-ethernet | LiteEth |
|---|---|---|---|
| ARP cache written by | solicited replies | any ARP frame, requests and unsolicited replies included | solicited replies |
| Conflicting claim | never overwrites | cache policy not visible in `arp.v` | writes round-robin, no existing-entry check |
| IP conflict detection | yes | none in `arp.v` | none in `arp.py` |
| Why a frame was not delivered | one code per frame | several error flags (header, payload length, IP checksum, ARP failure) | no receive status outputs in `arp.py` |
| Also offers | - | 10G, IP and UDP interfaces | DHCP, Etherbone, LiteX integration |

**Accepting only solicited replies is not new**: LiteEth does it. What was not found in the files read is the
combination with no-overwrite, conflict detection and per-frame verdicts. Commercial cores (for example CAST UDPIP-1G)
could not be examined: the datasheet could not be fetched. A 1G MAC and stack in [arXiv:1510.01384](https://arxiv.org/abs/1510.01384)
reports 3384 LUTs and 3467 FFs on a Kintex-7 (its HTML version, summarised table); different device, tool and features,
so it is not a like-for-like comparison.

## What is measured (simulation)
* `tb/tb_udp_ip.v`: a forged reply and a forged request for a cached host are refused, the next datagram goes to the
  real MAC, the address is resolved again, and a conflicting announcement is reported. 23 frames are compared byte
  for byte with Python.
* Same bench: 600 randomly damaged or cut frames gave exactly one verdict each, and no payload was output without a
  matching verdict. This is random testing, not a proof.
* `tb/tb_udp_perf.v`: figures in the user guide.
* Not measured: a real network, a real spoofing tool, or the area cost of these features on their own.

## Patents and originality
The RTL was written for this library; no third-party RTL was copied. The other projects' files were read only to
describe their behaviour. A few web searches for related patents were made. **That is not a freedom-to-operate
search or legal advice.**

Not used, on purpose: keeping a cut-through UDP checksum valid with a compensation word in the payload, which is claimed
in [US9281990](https://patents.google.com/patent/US9281990B2/en); and checking the ARP sender address against the
Ethernet source as an anti-spoofing method, close to what [US8804729](https://patents.google.com/patent/US8804729B1/en)
describes. Solicited-reply filtering and address conflict detection (RFC 5227) are long-published practice.

## Sources
* [verilog-ethernet](https://github.com/alexforencich/verilog-ethernet): [arp.v](https://raw.githubusercontent.com/alexforencich/verilog-ethernet/master/rtl/arp.v), [udp_complete.v](https://raw.githubusercontent.com/alexforencich/verilog-ethernet/master/rtl/udp_complete.v)
* LiteEth: [core/arp.py](https://raw.githubusercontent.com/enjoy-digital/liteeth/master/liteeth/core/arp.py)
* [Taxi README](https://raw.githubusercontent.com/fpganinja/taxi/master/README.md)
* Fodisch et al., [A synchronous Gigabit Ethernet protocol stack for high-throughput UDP/IP applications](https://arxiv.org/abs/1510.01384)
