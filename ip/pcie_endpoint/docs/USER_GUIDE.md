# pcie_endpoint - User Guide

## 1. Overview
A PCI Express **transaction-layer target**: it turns the host's memory reads and writes, received as Transaction
Layer Packets (TLPs), into AXI4-Lite accesses and returns the completions.

**It is not a PCIe controller.** There is no PHY, no data link layer (no DLLPs, LCRC, ACK/NAK, flow control) and no
configuration space. You need a PCIe hard block or a soft controller that provides those and hands over TLPs.
No PCI-SIG compliance testing and no hardware testing has been done; see section 9.

## 2. Parameters
| Name | Default | Description |
|------|---------|-------------|
| `BAR_AW` | 16 | The BAR window is 2^`BAR_AW` bytes (12 to 32). The AXI address is the low `BAR_AW` bits of the request address |
| `MPS_BYTES` | 128 | Max_Payload_Size: 128, 256, 512, 1024, 2048 or 4096. Sets the payload buffer and the completion size |

`MPS_BYTES` must not exceed the Max_Payload_Size that the system programs into the device.

## 3. Ports
| Group | Signals |
|---|---|
| Clock, reset | `clk`, `rstn` (synchronous, active low) |
| Identity | `cfg_completer_id` = {bus, device, function}, taken from the hard block |
| Received TLPs | `rx_tdata[31:0]`, `rx_tvalid`, `rx_tlast`, `rx_tready` |
| Transmitted TLPs | `tx_tdata[31:0]`, `tx_tvalid`, `tx_tlast`, `tx_tready` |
| AXI4-Lite master | `m_axil_aw*`, `m_axil_w*`, `m_axil_b*`, `m_axil_ar*`, `m_axil_r*` |
| Events (one clock) | `err_unsupported`, `err_malformed`, `err_poisoned`, `err_unexpected_cpl`, `err_axi` |

`pcie_endpoint_x64` has the same ports with 64-bit streams (`rx_tkeep`/`tx_tkeep` are `FF`, or `0F` on a last beat
with one DW). The core inside stays 32 bits wide, so this changes the interface width, not the throughput.

### Stream format
One DW per 32-bit beat, `tlast` on the last DW of each TLP.
* **Header DWs** use the bit order of the PCIe specification: bits [31:29] of the first DW are Fmt[2:0].
* **Payload DWs** are little endian: bits [7:0] hold the lowest byte address.

### Connecting to a vendor block
Vendor interfaces differ, and no vendor-specific adapter is included.
* A block with a TLP stream may order payload bytes the other way inside each DW (Xilinx 7-series does): swap the
  payload bytes, not the header.
* The AMD UltraScale+ PCIe blocks use **descriptor** interfaces (CQ/CC/RQ/RC), not raw TLPs. They need a
  descriptor-to-TLP adapter, which is not part of this core.
* The block must do the **BAR matching** and forward only memory requests that belong to this window.

## 4. Behaviour
| Received TLP | Action |
|---|---|
| Memory Write (3DW or 4DW) | AXI4-Lite writes, one per DW. First and last byte enables become `WSTRB`. DWs with no byte enabled are skipped |
| Memory Read | AXI4-Lite reads, then one or more Completions with Data |
| Zero-length read | One completion with one DW of zeros. No AXI access |
| IO, Configuration, locked read, AtomicOp | Completion with status Unsupported Request, `err_unsupported` |
| Message | Dropped, `err_unsupported` |
| Completion | Dropped, `err_unexpected_cpl` (this core never sends requests) |
| Poisoned write (EP = 1) | Dropped, `err_poisoned` |
| Malformed: wrong length, bad byte enables, request crossing 4 KB, payload above `MPS_BYTES`, undefined type, TLP prefix | Dropped without any AXI access, `err_malformed` |

* A read is split into completions that each end on an `MPS_BYTES` aligned address, so every split is also on a
  Read Completion Boundary. Byte Count and Lower Address follow the byte enables of the request.
* An AXI error response on a read ends the request with a **Completer Abort** completion. Writes are posted, so a
  write error only pulses `err_axi`.
* TLPs are handled **one at a time, in order**. A write is received and checked completely before the first AXI
  access. Reads therefore never overtake earlier writes.
* A digest (TD = 1) is accepted and ignored; ECRC is not checked.
* Requester ID, Tag (including the two upper tag bits), Traffic Class and Attributes are returned in completions.

## 5. Usage
```verilog
pcie_endpoint #(.BAR_AW(16), .MPS_BYTES(128)) u_ep (
    .clk(user_clk), .rstn(user_rstn), .cfg_completer_id({bus, dev, fn}),
    .rx_tdata(rx_tdata), .rx_tvalid(rx_tvalid), .rx_tlast(rx_tlast), .rx_tready(rx_tready),
    .tx_tdata(tx_tdata), .tx_tvalid(tx_tvalid), .tx_tlast(tx_tlast), .tx_tready(tx_tready),
    /* AXI4-Lite master ports and error pulses ... */);
```
Latch the error pulses and report them through your hard block's error inputs.

## 6. Throughput and latency
Measured in simulation with no stalls and an AXI4-Lite slave that answers in one clock, `MPS_BYTES` = 128:

| Figure | `pcie_endpoint` | `pcie_endpoint_x64` |
|---|---:|---:|
| Last request beat to first completion beat, 1 DW read (clocks) | 6 | 7 |
| 4096-byte read, until the last completion (clocks) | 4257 | 4801 |
| 128-byte write, until ready for the next TLP (clocks) | 165 | 182 |

That is about 1 byte per clock for reads and 0.8 for writes: one AXI4-Lite access is outstanding at a time. This core
is meant for register and small buffer access, not for bulk data.

## 7. Verification
`tb/tb_pcie_endpoint.v` is a root-complex model that builds requests from the header layouts of the PCIe Base
Specification, keeps a byte-accurate copy of the BAR and checks every completion field. It covers all first byte
enables, all non-zero first/last enable pairs, every alignment against the split boundary, reads and writes up to 4 KB
of request length, 600 random transfers, AXI errors, each unsupported and malformed case in section 4, reset during a
read, and random back-pressure. The same tests run through the 64-bit wrapper.
Run `python scripts/run_tests.py pcie_endpoint` (Icarus Verilog).

### Clock needed per link
The 32-bit core moves 4 bytes per clock at most: 1.0 GB/s at 250 MHz, enough for the stream of a Gen1 x4, Gen2 x2 or
Gen3 x1 link. Its AXI4-Lite side is slower (section 6). It implements the non-FLIT TLP format; the FLIT-mode rates
of PCIe 6.x and 7.0 are not supported.

## 8. Limitations
* Target only: no requests are issued, so no DMA and no interrupts.
* One TLP at a time. Posted writes cannot pass a completion that is blocked on `tx_tready`, so the PCIe ordering
  rule for deadlock avoidance relies on the hard block always being able to take completions eventually.
* AXI4-Lite has no read strobes: a read fetches whole DWs even when some bytes are not enabled. Take care with
  registers that change when read.
* Messages are all flagged as unsupported, including those a full function would silently discard.
* No AtomicOps, TLP prefixes, ECRC, configuration space, power management or Function Level Reset handling.

## 9. What is not verified
Not run on hardware, not connected to any vendor hard block, and not checked with a third-party protocol checker.
The root-complex model is this core's own testbench, so a misreading of the specification could be in both.

## Sources of the field layouts
The PCI-SIG Base Specification was not available. Header bit positions, type codes and completion status codes were
cross-checked against [cocotbext-pcie tlp.py](https://github.com/alexforencich/cocotbext-pcie/blob/master/cocotbext/pcie/core/tlp.py)
and [verilog-pcie pcie_axil_master.v](https://github.com/alexforencich/verilog-pcie/blob/master/rtl/pcie_axil_master.v)
(both MIT; no code was copied). Byte Count and Lower Address rules, byte-enable rules, the 4 KB rule and completion
splitting rest on the author's knowledge of the protocol and are not confirmed by those files.

## FPGA and ASIC target
Every module has a `TARGET` parameter (`"FPGA"` by default, or `"ASIC"`), passed down to sub-modules. The logic is the
same for both: plain synchronous Verilog with no vendor primitives, latches or `initial` blocks. The payload buffer is
an array with one write port and an asynchronous read port (distributed RAM in an FPGA, flip-flops or a
register-file macro in an ASIC). The testbenches pass in both modes:
`python scripts/run_tests.py --target ASIC pcie_endpoint`.

<!-- perf:begin -->
## Performance

### Timing and area

Vivado 2026.2, out-of-context, post-route, on xcau10p-ffvb676-2-e (Artix UltraScale+, speed grade -2), `rtl/pcie_endpoint.v`
with default parameters, 300 MHz constraint. The 64-bit wrapper was not placed and routed.

| LUT | FF | DSP | BRAM | WNS (ns) | Est. Fmax |
|---:|---:|---:|---:|---:|---:|
| 407 | 226 | 0 | 0 | +0.785 | 392 MHz |

Timing is **met** at 300 MHz, setup and hold. Est. Fmax is 1 / (period - WNS). This is fabric timing only: the run does not
include a PCIe hard block and does not show that this part offers any particular link. Numbers change with the parameters,
the part and the tool version.

### Simulated waveform

![Waveform of pcie_endpoint](fig_waveform.svg)

The end of a memory read: the last AXI4-Lite reads, then the completion header and data on `tx_tdata` under
back-pressure.
<!-- perf:end -->
