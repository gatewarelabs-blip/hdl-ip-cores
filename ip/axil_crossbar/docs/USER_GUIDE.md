# axil_crossbar - User Guide

## 1. Overview
`NM` masters by `NS` slaves AXI4-Lite crossbar. It routes each request by address, arbitrates between masters
that want the same slave, and answers addresses that match no slave with DECERR so no master ever hangs.
Masters that talk to different slaves run in parallel.

## 2. Parameters
| Name | Default | Description |
|------|---------|-------------|
| `NM` | 2 | Number of master ports (the crossbar's `s_*` side) |
| `NS` | 2 | Number of slave ports (the crossbar's `m_*` side) |
| `AW` | 32 | Address width |
| `DW` | 32 | Data width |
| `SLAVE_BASE` | `{32'h1000_0000, 32'h0000_0000}` | Packed base addresses, slave s at `[s*AW +: AW]` |
| `SLAVE_MASK` | `{32'hF000_0000, 32'hF000_0000}` | Packed masks. Slave s is selected when `(addr & SLAVE_MASK[s]) == SLAVE_BASE[s]` |

Overlapping windows: the lowest matching slave number wins.

## 3. Ports
All buses are flattened: master i at `[i*W +: W]`, slave s at `[s*W +: W]`.
* `s_*` faces the masters (the crossbar is their slave): `s_awaddr`, `s_awprot`, `s_awvalid`, `s_awready`, `s_wdata`,
  `s_wstrb`, `s_wvalid`, `s_wready`, `s_bresp`, `s_bvalid`, `s_bready`, `s_araddr`, `s_arprot`, `s_arvalid`, `s_arready`,
  `s_rdata`, `s_rresp`, `s_rvalid`, `s_rready`.
* `m_*` faces the slaves with the same signal set and the opposite directions.
* Clock `aclk`, synchronous active-low reset `aresetn`.

## 4. Behaviour
* **Decode:** by `SLAVE_BASE` and `SLAVE_MASK` as above. No match gives an internal DECERR (2'b11) response on B or R.
* **Arbitration:** round-robin per slave, separate for the write and read paths.
* **One outstanding write and one outstanding read per master.** Responses therefore return in order (AXI4-Lite has no IDs).
* **Writes:** forwarded once the master presents AW and W together. They are then passed to the slave independently.
* **No buffering:** address and data are not registered, so the crossbar adds no latency registers, only arbitration state.
  Very wide or fast systems may need extra pipeline stages for timing.
* A master stays locked to its slave until the response has been returned.

## 5. Instantiation (2 masters, 3 slaves)
```verilog
axil_crossbar #(.NM(2), .NS(3), .AW(32), .DW(32),
    .SLAVE_BASE({32'h4000_0000, 32'h2000_0000, 32'h1000_0000}),
    .SLAVE_MASK({32'hF000_0000, 32'hF000_0000, 32'hF000_0000})) u_xbar (
    .aclk(aclk), .aresetn(aresetn),
    .s_awaddr({m1_awaddr, m0_awaddr}), /* ... the other s_* buses concatenated the same way ... */
    .m_awaddr({s2_awaddr, s1_awaddr, s0_awaddr}) /* ... */);
```

## 6. Verification
`tb/tb_axil_crossbar.v` runs 3x3, 1x1, 4x2 and 2x4 configurations with AXI-Lite slave models (random delays,
stability and address-window checkers) and concurrent masters that use private windows plus unmapped addresses.
Run with `python scripts/run_tests.py axil_crossbar`. Simulation only (Icarus Verilog); not synthesised, no
timing numbers are available.

## 7. Limitations
* AXI4-Lite only: no bursts, no IDs, no exclusive access, no out-of-order completion.
* Address map is fixed at build time. `awprot/arprot` are passed through and not checked.
* One outstanding transaction per master limits throughput on slow slaves.

## FPGA and ASIC target
Every module has a `TARGET` parameter (`"FPGA"` by default, or `"ASIC"`). It is passed down to sub-modules. For this core the logic is the same for both targets: the RTL is plain synchronous Verilog with no vendor primitives, no latches and no `initial` blocks. Run `python scripts/run_tests.py --target ASIC axil_crossbar` to repeat the tests in ASIC mode.

<!-- perf:begin -->
## Performance

Measured with Vivado 2026.2, out-of-context, post-route, on xcau10p-ffvb676-2-e (Artix UltraScale+, speed grade -2), default parameters, 300 MHz constraint.

![Performance of axil_crossbar](fig_performance.svg)

| LUT | FF | DSP | BRAM | WNS (ns) | Est. Fmax |
|---:|---:|---:|---:|---:|---:|
| 255 | 21 | 0 | 0 | +1.687 | 607 MHz |

Timing is **met** at 300 MHz. Numbers change with the parameters, the part and the tool version; re-run `vivado/synth_ooc.tcl` for your configuration.

### Simulated waveform

Taken from this core's own testbench (Icarus Verilog), busiest 36-clock window:

![Waveform of axil_crossbar](fig_waveform.svg)

<!-- perf:end -->
