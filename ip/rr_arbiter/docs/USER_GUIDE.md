# rr_arbiter - User Guide

## 1. Overview
N-requester round-robin arbiter with a **combinational one-hot grant** and an `advance` input that moves the
priority pointer. Used in front of shared buses, memory ports, AXI interconnect inputs and crossbars.

## 2. Algorithm
Two lowest-set-bit isolators (`x & -x`): one over `req & mask` (requesters *above* the last winner) and one over
all requests. If any masked request exists it wins, otherwise the plain lowest request wins (wrap-around).
After a grant the mask becomes "all bits above the granted bit". No loops, no N:1 muxes; the carry chain of the
fabric does the work, so cost grows linearly with N and the delay roughly with `log N`.

## 3. Parameters / ports
| Name | Default | Description |
|------|---------|-------------|
| `N` | 4 | Number of requesters (>= 2) |

| Port | Dir | Width | Description |
|------|-----|-------|-------------|
| `clk`, `rst` | in | 1 | Clock, synchronous reset (pointer returns to requester 0 first) |
| `req` | in | N | Request vector (hold while waiting) |
| `cfg_en` | in | N | **Run-time**: 1 = requester participates; disabled requesters never win (port masking, power-down, dynamic reconfiguration) |
| `cfg_fixed` | in | 1 | **Run-time** policy: 1 = fixed priority (index 0 highest, pointer frozen), 0 = round-robin |
| `advance` | in | 1 | Move the priority pointer past the current grant this cycle |
| `grant` | out | N | One-hot grant (all zero if `req == 0`), combinational from `req` and the pointer |
| `grant_valid` | out | 1 | `|req` |

## 4. Fairness
A requester that keeps `req` high is granted within at most `N-1` other grants (tested with random traffic). With
`advance` tied to the "transfer accepted" strobe the pointer moves only when the winner really used the resource;
tie `advance = 1'b1` for per-cycle arbitration.
Grants are not locked: if the winner drops `req` or a higher-priority requester appears before `advance`, the grant
changes. For multi-beat transfers keep the winner selected externally until `last` (grant lock register).

## 5. Example
```verilog
rr_arbiter #(.N(8)) u_arb (.clk(clk), .rst(rst), .req(port_req), .cfg_en(8'hFF), .cfg_fixed(1'b0), .advance(beat_done),
                           .grant(port_gnt), .grant_valid(any_req));
```
Index of the winner (if needed): OR-reduction tree / one-hot-to-binary encoder on `grant`.

## 6. Verification
`tb/tb_rr_arbiter.v` (N = 5): strict rotation under all-request load, 20 000 cycles of random requests with random
`advance` checking one-hot, grant subset of request, grant zero iff no request, no starvation beyond N-1 grants, and
pointer hold when `advance = 0`; then **run-time masks** (a disabled requester is never granted) and **fixed-priority mode** (always the lowest enabled index).

## 7. Limitations
Equal priority only (no weights/QoS); output is combinational - register it if timing requires and use `advance`
accordingly.

## FPGA and ASIC target
Every module has a `TARGET` parameter (`"FPGA"` by default, or `"ASIC"`). It is passed down to sub-modules. For this core the logic is the same for both targets: the RTL is plain synchronous Verilog with no vendor primitives, no latches and no `initial` blocks. Run `python scripts/run_tests.py --target ASIC rr_arbiter` to repeat the tests in ASIC mode.

<!-- perf:begin -->
## Performance

Measured with Vivado 2026.2, out-of-context, post-route, on xcau10p-ffvb676-2-e (Artix UltraScale+, speed grade -2), default parameters, 300 MHz constraint.

![Performance of rr_arbiter](fig_performance.svg)

| LUT | FF | DSP | BRAM | WNS (ns) | Est. Fmax |
|---:|---:|---:|---:|---:|---:|
| 15 | 4 | 0 | 0 | +2.509 | >800 MHz |

Timing is **met** at 300 MHz. Numbers change with the parameters, the part and the tool version; re-run `vivado/synth_ooc.tcl` for your configuration.

### Simulated waveform

Taken from this core's own testbench (Icarus Verilog), busiest 36-clock window:

![Waveform of rr_arbiter](fig_waveform.svg)

<!-- perf:end -->
