# noc_router - User Guide

## 1. Overview
Five-port wormhole router for a 2-D mesh Network-on-Chip. It uses XY dimension-order routing, several virtual
channels per port, credit-based flow control and round-robin allocation. Ports are LOCAL, NORTH (+y), EAST (+x),
SOUTH (-y) and WEST (-x).

## 2. Parameters
| Name | Default | Description |
|------|---------|-------------|
| `X_ID`, `Y_ID` | 0, 0 | Position of this router in the mesh |
| `CW` | 4 | Coordinate width. Mesh dimensions up to 2^CW |
| `DATAW` | 32 | Payload width, at least `2*CW` |
| `NVC` | 2 | Virtual channels per port |
| `DEPTH` | 4 | Flits of input buffering per port and VC, also the initial credits |

## 3. Ports
All buses are flattened: port p at `[p*W +: W]`, port numbers 0 = LOCAL, 1 = N, 2 = E, 3 = S, 4 = W.
| Port | Dir | Description |
|------|-----|-------------|
| `in_flit` | in | Flit `{tail, head, payload}`, `DATAW + 2` bits per port |
| `in_valid`, `in_vc` | in | Flit valid and its virtual channel |
| `in_credit` | out | One pulse per flit removed from an input FIFO, per port and VC |
| `out_flit`, `out_valid`, `out_vc` | out | Registered output flit, valid and VC |
| `out_credit` | in | Credit pulses returned by the receivers, per port and VC |
| `overflow` | out | Sticky error flag per input port. It only sets if the sender breaks the credit protocol |

## 4. Flits and packets
Flit types are HEAD = `01`, BODY = `00`, TAIL = `10` and single-flit packet = `11` (`{tail, head}`).
The head flit's payload carries the destination: `dest_x` in `payload[CW-1:0]` and `dest_y` in `payload[2*CW-1:CW]`.
The rest of the head payload and all body and tail payloads are free for the user. A packet stays on one VC end to end.
Flits of one packet are never interleaved with another packet on the same VC of a link, but different VCs share a link flit by flit.

## 5. Behaviour
* **Routing:** XY. First correct x (EAST if `dest_x > X_ID`, WEST if smaller), then y (NORTH if greater, SOUTH if smaller),
  then LOCAL. This is deadlock-free on a mesh.
* **Flow control:** a sender keeps a credit counter per VC, initially `DEPTH`. It may send only with a credit left and gets
  one back for every flit the receiver removes from its FIFO.
* **Allocation:** per input port one VC is chosen, then per output port one input, both round-robin. One flit per output per clock.
* **Wormhole:** a head flit reserves the output VC for its packet until the tail has passed. Other packets on that VC wait.
* **Latency:** two clocks per hop when uncontended (the outputs are registered).
* Mesh edges: leave the missing neighbour ports unconnected and tie their inputs to 0. A correct XY packet never uses them.

## 6. Connecting routers
Output port `E` of router (x, y) connects to input port `W` of router (x+1, y), and its `out_credit[E]` receives the
neighbour's `in_credit[W]`. N and S are connected in the same way. LOCAL is your network interface: drive
`in_*` from your packet source and return `out_credit[LOCAL]` pulses as your sink accepts flits.

## 7. Verification
`tb/tb_noc_router.v` builds three whole meshes (3x3 with 2 VCs, 2x2 with 1 VC and tight buffers, 4x3 with 3 VCs) with
random traffic: random destinations (including the local node), packet lengths from 1 to 7 flits and random
back-pressure at the sinks. It checks that every packet arrives exactly once at the right node on the VC it was
sent on, flits arrive in order with the right length, nothing leaves the mesh, no FIFO overflows and nothing deadlocks.
Run with `python scripts/run_tests.py noc_router`. Simulation with Icarus Verilog; see Performance for the Vivado results.

## 8. Limitations
* Fixed XY routing (no adaptive or table routing), mesh topology only, no QoS priorities, no multicast.
* The VC is chosen by the sender and kept end to end (no VC re-allocation).
* The router does not split or reorder packets across VCs. Deadlock freedom relies on XY routing and a mesh topology.
* The router has no network interface. Packetising, destination lookup and end-to-end ordering are the user's job.

## FPGA and ASIC target
Every module has a `TARGET` parameter (`"FPGA"` by default, or `"ASIC"`). It is passed down to sub-modules. For this core the logic is the same for both targets: the RTL is plain synchronous Verilog with no vendor primitives, no latches and no `initial` blocks. Memories are written as arrays: they infer block or distributed RAM in an FPGA flow. In an ASIC flow they become flip-flop arrays; for larger sizes replace them with the foundry's memory-compiler macros behind the same interface. The testbench passes in both modes. Run `python scripts/run_tests.py --target ASIC noc_router` to repeat the tests in ASIC mode.

<!-- perf:begin -->
## Performance

Measured with Vivado 2026.2, out-of-context, post-route, on xcau10p-ffvb676-2-e (Artix UltraScale+, speed grade -2), default parameters, 300 MHz constraint.

![Performance of noc_router](fig_performance.svg)

| LUT | FF | DSP | BRAM | WNS (ns) | Est. Fmax |
|---:|---:|---:|---:|---:|---:|
| 1928 | 770 | 0 | 0 | +0.083 | 308 MHz |

Timing is **met** at 300 MHz. Numbers change with the parameters, the part and the tool version; re-run `vivado/synth_ooc.tcl` for your configuration.

### Simulated waveform

Taken from this core's own testbench (Icarus Verilog), busiest 36-clock window:

![Waveform of noc_router](fig_waveform.svg)

<!-- perf:end -->
