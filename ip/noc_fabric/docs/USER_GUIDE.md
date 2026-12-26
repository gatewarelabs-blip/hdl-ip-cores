# noc_fabric - User Guide

## 1. Overview
A W x H mesh Network-on-Chip with priority classes, built from routers that extend this library's `noc_router`:
XY routing, wormhole switching, credit flow control. Each class has its own virtual channels, higher classes win
arbitration, and a starvation limit keeps lower classes moving.

![noc_fabric mesh](fig_fabric.svg)

## 2. Parameters (compile time)
| Name | Default | Description |
|------|---------|-------------|
| `TARGET` | `"FPGA"` | `"FPGA"` or `"ASIC"`, see section 9 |
| `W`, `H` | 4, 4 | Mesh columns and rows, 1 to 16 each |
| `DATAW` | 32 | Payload bits per flit, at least 8 |
| `NCLS` | 2 | Priority classes. Class `NCLS-1` is the highest |
| `VPC` | 1 | Virtual channels per class. Total `NVC = NCLS * VPC` |
| `DEPTH` | 4 | Buffered flits per port and VC, also the initial credits |
| `STARVE_LIMIT` | 64 | Clocks a sendable class may lose in a row before it is served once. 0 = pure priority |

## 3. Ports
Node `n = y*W + x`. Buses are flattened, node n at `[n*width +: width]`.

| Port | Dir | Width per node | Description |
|------|-----|------|-------------|
| `clk`, `rst` | in | - | Clock and synchronous active-high reset |
| `s_flit`, `s_valid`, `s_vc` | in | `DATAW+2`, 1, VC number | Injection |
| `s_credit` | out | `NVC` | One pulse per flit the fabric has taken, per VC |
| `m_flit`, `m_valid`, `m_vc` | out | `DATAW+2`, 1, VC number | Ejection (registered) |
| `m_credit` | in | `NVC` | Pulse once per flit your sink has consumed |
| `overflow` | out | 1 | Sticky error: a sender ignored the credits |

## 4. Sending and receiving
A flit is `{tail, head, payload}`: head `01`, body `00`, tail `10`, single-flit packet `11`.

* The head payload carries the destination: `dest_x = payload[3:0]`, `dest_y = payload[7:4]`. All other bits are yours.
* The VC selects the class: `class = vc / VPC`. A packet stays on its VC from end to end.
* **Sender:** keep one credit counter per VC, starting at `DEPTH`. Send only with a credit left, count it down, and
  count it up on each `s_credit` pulse.
* **Receiver:** you have `DEPTH` flits of space per VC. Pulse `m_credit` once for each flit you free.
* Do not start a second packet on a VC before the tail of the first has been sent. Flits of different VCs may interleave.
* Destinations must be inside the mesh. The fabric does not check this.

## 5. Behaviour
* **Latency** without contention: `2*hops + 1` clocks from the edge that takes the head flit to the edge that puts
  it on `m_flit` (checked in simulation over 6 hops: 13 clocks). One flit per link per clock.
* **Arbitration** at each router output: highest class with a flit that can move; round-robin among the VCs of that
  class. With `STARVE_LIMIT > 0`, a class that has lost that many clocks goes first once.
* **Ordering:** packets with the same source, destination and VC arrive in the order sent. With `VPC > 1`, packets on
  different VCs can overtake each other.
* **Deadlock:** XY routing and fixed VCs rule out routing deadlock. Your sinks must keep consuming; if a sink waits
  for its own node to send first (request and reply), put requests and replies in different classes.

## 6. Example
```verilog
noc_fabric #(.W(4), .H(4), .DATAW(32), .NCLS(2), .STARVE_LIMIT(64)) noc (
    .clk(clk), .rst(rst),
    .s_flit(s_flit), .s_valid(s_valid), .s_vc(s_vc), .s_credit(s_credit),
    .m_flit(m_flit), .m_valid(m_valid), .m_vc(m_vc), .m_credit(m_credit),
    .overflow(overflow));
```

## 7. Verification
`python scripts/run_tests.py noc_fabric` (add `--target ASIC`). The testbench runs seven fabrics (3x3, 4x3 with four
classes, 2x2 with two VCs per class, a 4x1 line, and three hot-spot fabrics) and checks: every packet delivered
exactly once to the right node on its VC, flit order and packet length, order per stream, nothing leaving the mesh,
no overflow, no deadlock, lower latency for the high class, and progress of the low class under a flood.
Result: 8980 packets, passing in both targets (Icarus Verilog). In the flood test the low class delivered 50 packets
with `STARVE_LIMIT = 32` and none with 0.

## 8. Limitations
* Mesh only, XY routing only, no multicast, no VC re-allocation, no network interface (packetising is yours).
* Strict priority gives no bandwidth shares and no latency bound. A higher class can still delay a lower one heavily.
* `STARVE_LIMIT` counts clocks in which the class could have moved; it is not a latency guarantee.
* Run-time weights, rate limits and statistics are not part of this edition.
* Verified in simulation only; not tested on hardware, and no formal proof.

## 9. FPGA and ASIC target
`TARGET` is passed down to the buffers. `"FPGA"` writes the buffer RAM on every push (short path into distributed
RAM). `"ASIC"` skips the write for a flit that bypasses the RAM, saving flip-flop toggles. Behaviour at the ports is
the same. No vendor primitives, latches or `initial` blocks are used. ASIC timing, area and power have **not** been
measured; for large `DEPTH` consider memory macros.

## 10. Performance
### Timing and size
Vivado 2026.2, out-of-context, post place-and-route, xcau10p-ffvb676-2-e, 300 MHz constraint, default parameters.
Out-of-context timing covers register-to-register paths only.

| Block | LUT | FF | BRAM | DSP | Setup slack (ns) | Est. Fmax |
|---|---:|---:|---:|---:|---:|---:|
| One interior router (X_ID = Y_ID = 1) | 2019 | 900 | 0 | 0 | +0.290 | 328 MHz |
| 2 x 2 mesh (four corner routers) | 4004 | 2268 | 0 | 0 | +0.315 | 331 MHz |

Larger meshes were **not** implemented. Reproduce with
`vivado -mode batch -source syn/impl.tcl -tclargs router noc_fabric_router 300 X_ID:1 Y_ID:1`
(use `:` between name and value; the Windows Vivado launcher splits arguments at `=`).

### Latency and priority (simulation)
4x4 mesh, uniform random destinations, 4-flit packets, sinks always ready. Class 1 offers 0.05 flits/node/clock,
class 0 the load shown. Latency is from packet creation (source queueing included) to the tail leaving the fabric,
over packets created in a 6000-clock window.

| Class 0 offered | Class 0 accepted | Class 0 mean / max | Class 1 mean / max |
|---:|---:|---:|---:|
| 0.05 | 0.048 | 12 / 29 | 11 / 22 |
| 0.10 | 0.098 | 12 / 31 | 11 / 23 |
| 0.20 | 0.198 | 13 / 53 | 11 / 22 |
| 0.30 | 0.300 | 16 / 78 | 11 / 26 |
| 0.40 | 0.404 | 26 / 145 | 11 / 25 |
| 0.50 | 0.481 | 338 / 1468 | 11 / 20 |
| 0.60 | 0.475 | 1213 / 3456 | 11 / 22 |
| 0.70 | 0.484 | 1952 / 4629 | 11 / 22 |

![Latency against load](fig_latency.svg)

Class 0 saturates near 0.48 flits/node/clock; beyond that its latency is source queueing and grows with the length of
the run. Class 1 is unaffected. This is one traffic pattern at a light high-class load: it is **not** a latency bound.
