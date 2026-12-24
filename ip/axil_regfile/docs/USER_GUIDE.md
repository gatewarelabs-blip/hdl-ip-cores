# axil_regfile - User Guide

## 1. Overview
AXI4-Lite slave exposing `NUM_REGS` 32-bit registers. Registers can be read/write (stored internally, driven
to the fabric on `reg_out`) or read-only status (value taken from `reg_in`). Used as the control/status block
of almost any IP.

## 2. Parameters
| Name | Default | Description |
|------|---------|-------------|
| `NUM_REGS` | 8 | Number of 32-bit registers (word address 0 .. NUM_REGS-1) |
| `AW` | 5 | AXI address width, must satisfy `AW >= 2 + clog2(NUM_REGS)` |
| `RO_MASK` | 0 | Bit n = 1 -> register n is read-only and returns `reg_in[n*32 +: 32]` |
| `RESET_VALUES` | 0 | Packed reset values (`reg n` at `[n*32 +: 32]`) |

Register n is at byte address `4*n`.

## 3. Ports
Standard AXI4-Lite slave signals (`awaddr/awvalid/awready`, `wdata/wstrb/wvalid/wready`, `bresp/bvalid/bready`,
`araddr/arvalid/arready`, `rdata/rresp/rvalid/rready`), clock `aclk`, synchronous active-low reset `aresetn`
(no `awprot/arprot`; leave unconnected / tie off in the interconnect).

User side:
| Port | Dir | Width | Description |
|------|-----|-------|-------------|
| `reg_out` | out | NUM_REGS*32 | Current value of every register (RO registers show their stored, never-written value) |
| `reg_in` | in | NUM_REGS*32 | Status values returned for registers flagged in `RO_MASK` |

## 4. Behaviour
* **Write**: accepted when `AWVALID & WVALID` are both high and no response is pending (`awready = wready = 1`
  in that cycle); the register is updated byte-wise by `WSTRB`; `BVALID` is raised with OKAY.
* **Read**: `arready = arvalid & ~rvalid`; data (and `rresp`) are registered, `rvalid` stays until `rready`.
* **Errors**: address >= `NUM_REGS` -> `SLVERR` (2'b10) on B/R; write has no effect, read data = 0.
* Writes to a read-only register are acknowledged with OKAY and discarded.
* One outstanding transaction per channel; reads and writes are independent.
* Control-register bits are held until written again; there is no self-clearing logic - for pulse/"go" bits
  clear them in the fabric by feeding the cleared value back through an extra write, or add edge detection on `reg_out`.

## 5. Software view (example)
| Offset | Name | Access | Reset |
|--------|------|--------|-------|
| 0x00 | CTRL | R/W | `RESET_VALUES[31:0]` |
| 0x04 .. | user | R/W | 0 |
| 0x14 | STATUS (idx 5, in `RO_MASK`) | R | from `reg_in` |

## 6. Instantiation
```verilog
axil_regfile #(.NUM_REGS(6), .AW(5), .RO_MASK(6'b100000),
               .RESET_VALUES({32'h0,32'h0,32'h0,32'h0,32'h0,32'hCAFE0001})) u_regs (
    .aclk(aclk), .aresetn(aresetn),
    .awaddr(s_awaddr), .awvalid(s_awvalid), .awready(s_awready),
    .wdata(s_wdata), .wstrb(s_wstrb), .wvalid(s_wvalid), .wready(s_wready),
    .bresp(s_bresp), .bvalid(s_bvalid), .bready(s_bready),
    .araddr(s_araddr), .arvalid(s_arvalid), .arready(s_arready),
    .rdata(s_rdata), .rresp(s_rresp), .rvalid(s_rvalid), .rready(s_rready),
    .reg_out(ctrl_regs), .reg_in({status, 160'd0}));
```
In Vivado IP Integrator wrap the module (right-click -> Create Module Reference); the AXI ports are inferred as
`S_AXI` when named `s_axi_*`.

## 7. Verification
`tb/tb_axil_regfile.v`: reset values, write/readback of registers, byte strobes, AW before W (W delayed 3 clocks),
read-only register tracking `reg_in`, write-to-RO discarded, out-of-range read/write -> SLVERR with no side effects.

## 8. Limitations
No `AxPROT`, no burst (AXI4-Lite has none), 32-bit data only.
