# dram_ctrl - User Guide

## 1. Overview
Command-level **SDRAM / DDR-style controller front end**. It is the protocol and scheduling layer: it initialises the
device, tracks every bank, issues ACT / RD / WR / PRE / REF commands only when all timing constraints are met, keeps
rows open between accesses and refreshes the memory.

**What it is not:** a PHY. The command bus, the data bus and the read sampling are at controller-clock level, one
command per clock and **one DW-bit word per access (burst length 1)**. A real DDR2, DDR3 or DDR4 interface needs a
vendor PHY or serdes (calibration, DQS capture, ODT, leveling) between this block and the pins. That part is not
provided. It has only been simulated against a behavioural SDRAM model with timing checks. **It has never run on hardware.**

## 2. Parameters
| Name | Default | Description |
|------|---------|-------------|
| `ROW_W`, `BANK_W`, `COL_W` | 13, 2, 10 | Address fields. `COL_W <= 10` (A10 stays 0 for column addresses) |
| `DW` | 32 | Data width, a multiple of 8 |
| `T_RCD`, `T_RP`, `T_RAS`, `T_RFC`, `T_WR`, `T_RRD`, `T_MRD` | 3, 3, 7, 10, 3, 2, 2 | Device timings in controller clocks |
| `CL` | 3 | CAS latency in clocks, at least 1. Read data is sampled CL clocks after the clock edge that samples RD |
| `CWL` | 0 | Write latency. Write data is presented CWL clocks after the WR command (0 = together with it) |
| `T_REFI` | 780 | Refresh interval in clocks |
| `T_INIT` | 200 | Power-up wait before the init sequence |

All timing values are numbers of controller clocks: take the datasheet value in ns, divide by the clock period and
round up. Requirements: the actual refresh interval must satisfy the device's tREFI with margin.

## 3. Ports
User side: `clk`, `rst` (synchronous, active high), `req_valid`, `req_ready`, `req_we`, `req_addr` (`{row, bank, col}`),
`req_wdata`, `req_be` (1 = write that byte), `resp_valid`, `resp_rdata`, `init_done`.

Command side (registered, one command per clock): `cmd_cke`, `cmd_cs_n`, `cmd_ras_n`, `cmd_cas_n`, `cmd_we_n`, `cmd_ba`,
`cmd_a`, and data `dq_o`, `dq_oe`, `dm` (active-high write mask), `dq_i`.

Command encoding `{cs_n, ras_n, cas_n, we_n}`: NOP 0111, ACT 0011, RD 0101, WR 0100, PRE 0010, REF 0001, MRS 0000.
`cmd_a` carries the row (ACT), the column (RD/WR), A10 = precharge-all (PRE) or the mode register value (MRS).

## 4. Behaviour
* **Init:** after `T_INIT` clocks: PREA, REF, REF, MRS. The mode register is CL in A[6:4] and burst length 1 (A[2:0] = 0).
  `init_done` goes high when the sequence is finished. Requests are not accepted before then.
* **Open-page policy:** a hit in the open row needs no ACT or PRE. A miss does PRE (if needed), ACT, then the access.
* **Per-bank timers:** tRCD, tRP, tRAS, write recovery (`T_WR`) and tRRD between ACTs, all enforced by the controller.
* **Write then read:** a read is not issued until the write data has been sent (turnaround enforced).
* **Refresh:** every `T_REFI` clocks, when idle, PREA then REF, waiting `T_RFC`.
* One request at a time. A read response arrives as `resp_valid` with `resp_rdata`. A write is complete when `req_ready` returns.

## 5. Verification
`tb/tb_dram_ctrl.v` contains an SDRAM model that checks init order, command legality, tRCD / tRP / tRAS / write
recovery / tRFC / tMRD / tRRD, the refresh interval, bus contention, write-to-read turnaround and the mode register
value. Random requests (row hits, bank conflicts, idle gaps) are compared with a shadow memory, over three
configurations (SDR-like CL=3, DDR-like CL=2 CWL=2 with 16 bit data, minimum timing CL=1 with 8 bit data). A fourth
instance with controller timings that are too short must be flagged, which shows the checker works.
Run with `python scripts/run_tests.py dram_ctrl`.

## 6. Limitations
* No PHY, DQS, DDR data pairing, calibration, ODT or ZQ. Not usable on a DDR3/DDR4 DIMM by itself.
* Burst length 1 only, one request in flight, no bank-parallel scheduling, no AXI front end.
* Verified in simulation against an idealised behavioural model. Not checked against any specific device's
  datasheet or on hardware.

## FPGA and ASIC target
Every module has a `TARGET` parameter (`"FPGA"` by default, or `"ASIC"`). It is passed down to sub-modules. For this core the logic is the same for both targets: the RTL is plain synchronous Verilog with no vendor primitives, no latches and no `initial` blocks. Memories are written as arrays: they infer block or distributed RAM in an FPGA flow. In an ASIC flow they become flip-flop arrays; for larger sizes replace them with the foundry's memory-compiler macros behind the same interface. The testbench passes in both modes. Run `python scripts/run_tests.py --target ASIC dram_ctrl` to repeat the tests in ASIC mode.

<!-- perf:begin -->
## Performance

Measured with Vivado 2026.2, out-of-context, post-route, on xcau10p-ffvb676-2-e (Artix UltraScale+, speed grade -2), default parameters, 300 MHz constraint.

![Performance of dram_ctrl](fig_performance.svg)

| LUT | FF | DSP | BRAM | WNS (ns) | Est. Fmax |
|---:|---:|---:|---:|---:|---:|
| 583 | 819 | 0 | 0 | +0.131 | 312 MHz |

Timing is **met** at 300 MHz. Numbers change with the parameters, the part and the tool version; re-run `vivado/synth_ooc.tcl` for your configuration.

### Simulated waveform

Taken from this core's own testbench (Icarus Verilog), busiest 36-clock window:

![Waveform of dram_ctrl](fig_waveform.svg)

<!-- perf:end -->
