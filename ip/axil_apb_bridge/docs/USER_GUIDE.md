# axil_apb_bridge - User Guide

## 1. Overview
AXI4-Lite slave to AMBA APB4 master bridge. It puts a single APB slave port behind an AXI4-Lite interface,
the usual way to attach low-speed peripherals to a memory-mapped fabric. For several APB slaves, put an
APB decoder/mux behind the bridge.

## 2. Parameters
| Name | Default | Description |
|------|---------|-------------|
| `AW` | 16 | Address width of the AXI side and of `paddr` |
| `DW` | 32 | Data width (APB is normally 32 bits; strobes are `DW/8` wide) |

## 3. Ports
* AXI4-Lite slave: `aclk`, `aresetn` (synchronous, active low), `awaddr/awvalid/awready`, `wdata/wstrb/wvalid/wready`,
  `bresp/bvalid/bready`, `araddr/arvalid/arready`, `rdata/rresp/rvalid/rready`. No `awprot/arprot` input.
* APB4 master: `paddr`, `psel`, `penable`, `pwrite`, `pwdata`, `pstrb`, `pprot` (tied to 3'b000),
  `pready`, `prdata`, `pslverr`.

## 4. Behaviour
* One transaction at a time. A write needs `awvalid` and `wvalid` together and accepts both in the same cycle.
* Reads and writes are served alternately, so neither starves the other when both are pending.
* APB access is the standard two-phase one: SETUP (`psel=1, penable=0`), then ACCESS (`penable=1`), held until `pready`.
* The APB outputs are registered. Latency is 1 clock from the AXI request to `psel`, and 1 clock after `pready` to the AXI response.
* `pslverr` is returned as SLVERR (2'b10) on the B or R channel. A read still returns the data the slave drove.
* Otherwise the response is OKAY (2'b00).

## 5. Instantiation
```verilog
axil_apb_bridge #(.AW(16), .DW(32)) u_bridge (
    .aclk(aclk), .aresetn(aresetn),
    .awaddr(s_awaddr), .awvalid(s_awvalid), .awready(s_awready),
    .wdata(s_wdata), .wstrb(s_wstrb), .wvalid(s_wvalid), .wready(s_wready),
    .bresp(s_bresp), .bvalid(s_bvalid), .bready(s_bready),
    .araddr(s_araddr), .arvalid(s_arvalid), .arready(s_arready),
    .rdata(s_rdata), .rresp(s_rresp), .rvalid(s_rvalid), .rready(s_rready),
    .paddr(paddr), .psel(psel), .penable(penable), .pwrite(pwrite),
    .pwdata(pwdata), .pstrb(pstrb), .pprot(), .pready(pready),
    .prdata(prdata), .pslverr(pslverr));
```

## 6. Verification
`tb/tb_axil_apb_bridge.v` drives 730 transfers (reads and writes, some concurrent) into an APB slave model with
random wait states and an error address range. Protocol checkers verify the SETUP/ACCESS phases, the stability of
APB signals during a wait, and that every response code matches the expected one. Run with
`python scripts/run_tests.py axil_apb_bridge`. Simulation only (Icarus Verilog); not synthesised.

## 7. Limitations
* Throughput is one access per several clocks (no pipelining), which is normal for an APB bridge.
* `pprot` is fixed to 0 and AXI `awprot/arprot` are not used.
* APB write strobes follow `wstrb`; peripherals that ignore `pstrb` must be written with full words.
