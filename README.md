# Gateware Labs - open-source HDL IP cores

Vendor-neutral Verilog IP cores for FPGA and ASIC: SoC and NoC infrastructure, memory and DMA, error correction, RF and DSP, processors, security and common interfaces. Every core has a **self-checking testbench** and a **detailed user guide**. Basic versions are free and open source here (MIT licence). **Advanced versions** - run-time configurability and extended features - are available under a commercial licence from the Gateware Labs website (https://gatewarelabs.com).

[![Simulation](https://github.com/gatewarelabs-blip/hdl-ip-cores/actions/workflows/sim.yml/badge.svg)](https://github.com/gatewarelabs-blip/hdl-ip-cores/actions/workflows/sim.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Support on Ko-fi](https://img.shields.io/badge/Support-Ko--fi-FF5E5B?logo=ko-fi&logoColor=white)](https://ko-fi.com/gatewarelabs)

![Cloning the repository and running four testbenches](docs/demo.svg)

## Try it now
You need Git, Python 3 and the free [Icarus Verilog](https://bleyer.org/icarus/) simulator on your PATH. No Vivado, no board.

```
git clone https://github.com/gatewarelabs-blip/hdl-ip-cores.git
cd hdl-ip-cores
python scripts/run_tests.py uart crc_gen sync_fifo viterbi
```

Each core prints `PASS` when its self-checking testbench succeeds. These four took 23 seconds to simulate on our test PC. If they run for you, a star helps others find the project.

## What is in this repository

All cores below are the **basic edition**. Cores marked **A** also have an **advanced edition** (not in this repository) with the extra capabilities listed.

### Digital design building blocks
| IP | What it is | Basic edition |
|----|-----------|---------------|
| [`cdc_sync`](ip/cdc_sync) | N-flop synchroniser | `ASYNC_REG`, parameterised width and stages |
| [`sync_fifo`](ip/sync_fifo) | Single-clock FIFO | BRAM/LUTRAM inference, full depth usable, `level`, run-time depth limit and programmable full/empty thresholds |
| [`async_fifo`](ip/async_fifo) | Dual-clock (CDC) FIFO | Gray pointers, registered flags |
| [`axis_fifo`](ip/axis_fifo) | AXI4-Stream FIFO | tdata/tlast/tuser, 1 word/clk, run-time depth limit and prog-full |
| [`uart`](ip/uart) | UART transmitter and receiver | Mid-bit sampling, glitch rejection, run-time baud, data bits, parity and stop bits |
| [`spi_master`](ip/spi_master) | SPI master | Run-time divider, modes 0-3, word length, bit order |
| [`spi_slave`](ip/spi_slave) | SPI slave (counterpart of `spi_master`) | Single system clock domain, modes 0-3, 2..32-bit words, bit order, bursts |
| [`qspi_flash`](ip/qspi_flash) **A** | QSPI NOR flash controller with execute-in-place | AXI4-Lite registers and read window, program and erase. Simulation against our own flash model; flash pin timing not analysed; no hardware testing. *Advanced: run-time commands, lanes, dummy cycles, address width and clock divider* |
| [`i2c_master`](ip/i2c_master) | I2C master | Repeated start, clock stretching, run-time SCL speed |
| [`i2c_slave`](ip/i2c_slave) | I2C slave (counterpart of `i2c_master`) | Run-time 7-bit address, read and write, clock stretching |
| [`i3c_basic`](ip/i3c_basic) | I3C Basic controller and target | Address assignment, private transfers, common CCCs, in-band interrupts, error recovery. Not certified or conformance tested; no Hot-Join or controller hand-over. **MIPI patent terms apply to products: see the guide** |
| [`axil_regfile`](ip/axil_regfile) | AXI4-Lite register bank | Byte strobes, read-only registers, SLVERR |
| [`rr_arbiter`](ip/rr_arbiter) | Round-robin arbiter | Loop-free, scalable, run-time enables and policy |
| [`gpio`](ip/gpio) | GPIO with interrupts (AXI4-Lite) | Per-pin direction, edge interrupts, set/clear/toggle, edge recorder with clock counts |
| [`pwm`](ip/pwm) | Multi-channel PWM (AXI4-Lite) | Edge or centre aligned, glitch-free updates, 4-bit fractional duty |
| [`crc_gen`](ip/crc_gen) **A** | Parallel CRC generator and `crc_check` frame checker | Compile-time polynomial, 8..N bits per clock. *Advanced: run-time width, polynomial, init, xor-out, reflection* |
| [`eth_mac`](ip/eth_mac) **A** | 10/100/1000 Ethernet MAC | Full duplex, GMII or MII, AXI4-Stream, preamble, padding and FCS. No hardware testing. *Advanced: run-time address and VLAN filtering, jumbo frames, PAUSE, statistics, RGMII top* |
| [`udp_ip`](ip/udp_ip) **A** | UDP/IPv4 stack in logic | ARP, ping, UDP send and receive with no processor. IPv4 only; does not check received UDP checksums. No hardware testing. *Advanced: 8-entry ARP table, gateway routing, checksums in both directions, jumbo payloads, one multicast group* |
| [`usb_device`](ip/usb_device) **A** | USB full-speed device | Enumeration, one bulk OUT and one bulk IN endpoint. Simulation only, no USB-IF compliance testing. *Advanced: high speed over UTMI+ or ULPI, bulk, interrupt and isochronous endpoints, run-time descriptors* |
| [`vga_timing`](ip/vga_timing) | VGA sync and test-pattern generator | Sync, data enable, pixel coordinates and colour bars; fixed timing. VGA only |

### SoC and NoC infrastructure
| IP | What it is | Notes |
|----|-----------|-------|
| [`axil_apb_bridge`](ip/axil_apb_bridge) | AXI4-Lite to APB4 bridge | One APB slave port, SLVERR mapping, registered APB outputs |
| [`axil_crossbar`](ip/axil_crossbar) | AXI4-Lite crossbar, NM masters x NS slaves | Address decode, per-slave round-robin, DECERR for unmapped addresses, no latency registers |
| [`axi_dma`](ip/axi_dma) | Memory-to-memory DMA with an AXI4 master port | INCR bursts that never cross 4 KB, store-and-forward, error reporting |
| [`sram_ctrl`](ip/sram_ctrl) | Asynchronous SRAM controller | 8/16/32 bit, datasheet-based timing parameters, registered pins |
| [`dram_ctrl`](ip/dram_ctrl) | SDRAM / DDR-style controller **front end** | Command level only: needs a vendor PHY for real DDR2/3/4. Simulation against a behavioural model only |
| [`noc_router`](ip/noc_router) | Wormhole mesh NoC router | XY routing, virtual channels, credit-based flow control |
| [`noc_fabric`](ip/noc_fabric) | W x H mesh NoC with priority classes | Virtual channels per class, strict priority with a starvation limit |
| [`pcie_endpoint`](ip/pcie_endpoint) | PCI Express transaction-layer target | TLPs to AXI4-Lite. **Not a PCIe controller**: needs a hard block or soft controller for PHY, data link and configuration. No compliance or hardware testing |
| [`d2d_bridge`](ip/d2d_bridge) **A** | AXI4-Lite chip-to-chip bridge | Own source-synchronous link protocol with CRC-32, no retry. No hardware testing. *Advanced: AXI4 bursts, replay, credit flow control, bad-lane avoidance, link recovery without reset* |
| [`intc`](ip/intc) | Interrupt controller (AXI4-Lite) | Up to 32 level or edge sources, masking, software set, fixed priority |
| [`timer`](ip/timer) | Timer (AXI4-Lite) | 32-bit, prescaler, periodic or one-shot match, input capture |
| [`watchdog`](ip/watchdog) | Window watchdog (AXI4-Lite) | Keyed kick, optional window, cannot be disabled once enabled, reset cause kept. Not a safety product |

### Forward error correction
| IP | What it is | Basic edition |
|----|-----------|---------------|
| [`reed_solomon`](ip/reed_solomon) **A** | RS encoder and decoder over GF(2^M) | Compile-time t and block length, 1 symbol/clk, back-to-back blocks, error count and fail flag. *Advanced: run-time t and block length* |
| [`viterbi`](ip/viterbi) **A** | Convolutional encoder and Viterbi decoder | K=7 (171,133) default, 1 bit/clk, soft decision, erasure inputs for puncturing. *Advanced: run-time generators, constraint length, inversion, decision delay* |
| [`scrambler`](ip/scrambler) **A** | Scrambler, `descrambler` and PRBS | Compile-time LFSR, additive and multiplicative modes. *Advanced: run-time polynomial, seed, mode, bit order* |
| [`interleaver`](ip/interleaver) **A** | Block and convolutional interleaver, with `deinterleaver` and `conv_deinterleaver` | Fixed row-column geometry and fixed Forney (B, M). *Advanced: run-time geometry, LTE QPP, table permutations, programmable B and M* |
| [`ldpc`](ip/ldpc) **A** | LDPC encoder and decoder | Our own (432,216) code, not a standard one; layered min-sum, serial. Patents may apply to layered decoding. *Advanced: parity-check matrix loaded at run time, parallel checks, custom quasi-cyclic and DVB-S2 style codes (standard tables not included)* |
| [`bch`](ip/bch) **A** | BCH encoder and decoder | Corrects 1 or 2 bit errors per block, bit serial, default BCH(63,51). *Advanced: run-time codes up to 12 errors, several bits per clock, DVB-S2/S2X/T2 outer codes* |

### RF and DSP
| IP | What it is | Basic edition |
|----|-----------|---------------|
| [`cordic`](ip/cordic) | Pipelined CORDIC | Full-circle phase, 1 result/clk, shift-add only |
| [`nco_dds`](ip/nco_dds) | NCO / DDS with I/Q output | 32-bit phase, CORDIC based (no ROM, no multipliers) |
| [`cic_decimator`](ip/cic_decimator) **A** | CIC decimation filter | Fixed ratio, multiplier-free. *Advanced: run-time ratio, rounding, saturation, scaling* |
| [`cic_interpolator`](ip/cic_interpolator) **A** | CIC interpolation filter (counterpart of `cic_decimator`) | Fixed ratio, multiplier-free. *Advanced: run-time ratio, rounding, saturation, scaling* |
| [`fir_filter`](ip/fir_filter) **A** | Transposed-form FIR | One DSP slice per tap, constant coefficients. *Advanced: run-time coefficient reload and scaling* |
| [`fft`](ip/fft) **A** | Streaming radix-2 SDF FFT and `ifft_r2sdf` inverse | Fixed size up to 1024 points, 1 sample/clk. *Advanced: run-time size and inverse transform* |
| [`ddc`](ip/ddc) **A** | Digital down-converter | NCO + mixer + dual CIC, fixed ratio. *Advanced: run-time ratio, scaling and LO phase* |
| [`duc`](ip/duc) **A** | Digital up-converter (counterpart of `ddc`) | Dual CIC interpolator + NCO mixer, real output. *Advanced: run-time ratio and scaling, LO phase offset, complex I/Q output* |

### Processors, compute and security
| IP | What it is | Basic edition |
|----|-----------|---------------|
| [`riscv_rv32i`](ip/riscv_rv32i) **A** | RISC-V RV32I processor with RAM | Small multi-cycle core for learning; no interrupts or debug. Official architecture tests not run. *Advanced: 5-stage pipeline with multiply and divide, machine-mode CSRs, precise exceptions and interrupts* |
| [`matmul`](ip/matmul) **A** | Systolic matrix multiply engine | N x N INT8 array over AXI-Stream with exact INT32 results. *Advanced: run-time matrix sizes with tiling, INT8, BF16 and FP8 formats* |
| [`fpu`](ip/fpu) **A** | Floating-point add, subtract and multiply | FP32 or BF16. Not IEEE 754 certified; no hardware testing. *Advanced: run-time FP32, BF16 and FP8 formats* |
| [`aes`](ip/aes) **A** | AES-128 encryption and decryption | FIPS 197 block cipher, one round per clock. Not side-channel hardened, not FIPS 140 validated; export rules may apply. *Advanced: 128/192/256-bit keys, ECB, CTR and GCM* |
| [`sha3`](ip/sha3) **A** | SHA-3 and SHAKE hash core | FIPS 202, one Keccak round per clock. Not side-channel hardened, not NIST validated. *Advanced: run-time function and output length, unlimited SHAKE output, cSHAKE/KMAC padding byte, more rounds per clock* |
| [`mlkem`](ip/mlkem) **A** | ML-KEM (FIPS 203) post-quantum key encapsulation | Key generation, encapsulation, decapsulation. Not side-channel protected, not NIST validated; no hardware testing. *Advanced: parameter set selectable at run time* |

Every IP has a user guide in `ip/<name>/docs/USER_GUIDE.md`: parameters, ports, timing, usage, verification and limitations.

**Paired functions are all present.** Transmit and receive halves exist for every pair: `scrambler` / `descrambler`, `interleaver` / `deinterleaver`, `conv_interleaver` / `conv_deinterleaver`, `crc_gen` / `crc_check`, `fft_r2sdf` / `ifft_r2sdf`, `rs_encoder` / `rs_decoder`, `conv_encoder` / `viterbi_decoder`, `uart_tx` / `uart_rx`, `spi_master` / `spi_slave`, `i2c_master` / `i2c_slave`, `i3c_controller` / `i3c_target`, `cic_decimator` / `cic_interpolator`, `ddc` / `duc`, `aes_encrypt` / `aes_decrypt`, `bch_encoder` / `bch_decoder`, `ldpc_encoder` / `ldpc_decoder`, `eth_mac_tx` / `eth_mac_rx`, `udp_ip_tx` / `udp_ip_rx`. The advanced editions have the same pairs.

### On the roadmap
Advanced editions of the crossbar, DMA and NoC router (pipelining, multiple outstanding transactions, scatter-gather, adaptive routing and QoS), and further interfaces. Roadmap items are not available yet.

**FPGA and ASIC.** Every module has a `TARGET` parameter (`"FPGA"` by default, `"ASIC"`). The two differ only where silicon and FPGAs differ: clock-domain synchronisers use vendor attributes and power-up values in the FPGA mode and plain flip-flops in the ASIC mode, and there are no `initial` blocks in the logic. Memories infer RAM on FPGAs and become flip-flop arrays in an ASIC flow (swap in memory-compiler macros for large sizes). `python scripts/run_tests.py --target ASIC` re-runs the whole regression in ASIC mode.

Design rules: no latches, no combinational loops, synchronous resets only where needed, one clock per module unless it is a CDC block, all parameters documented in the file header.

![Fmax of every core](docs/fmax_all.svg)

## Quick start

### Simulate (no Vivado needed)
```powershell
# needs Icarus Verilog (winget install Icarus.Verilog) and Python 3
python scripts/run_tests.py            # all IPs
python scripts/run_tests.py uart crc_gen
```

### Vivado
```powershell
# create a project (sources + testbench) for one IP, optionally run xsim
vivado -mode batch -source vivado/create_project.tcl -tclargs uart xc7a35tcpg236-1 sim

# out-of-context synthesis + utilisation/timing reports in build/reports/<ip>/
vivado -mode batch -source vivado/synth_ooc.tcl -tclargs sync_fifo xc7a35tcpg236-1 200
```
Default part is the Artix-7 on the Basys 3; pass any installed part as the 2nd argument.

## Repository layout
```
ip/<name>/rtl     synthesizable sources
ip/<name>/docs    USER_GUIDE.md
ip/<name>/tb      self-checking testbench (prints TEST PASSED / FAILED)
ip/<name>/sim.f   file list (last entry = testbench)
ip/<name>/ip.tcl  top module / testbench names for the Vivado scripts
vivado/           project + synthesis Tcl
scripts/          run_tests.py, gen_tables.py (CORDIC arctan / FFT twiddle generator)
```

## Status and honesty note
All testbenches pass in Icarus Verilog; DSP cores are checked against floating-point reference models, and the SoC cores against protocol-checking behavioural models (the NoC router in whole random-traffic meshes). Post-route Vivado 2026.2 results are in [docs/PERFORMANCE.md](docs/PERFORMANCE.md) (Artix UltraScale+ `xcau10p`, 300 MHz constraint, default parameters); `gpio`, `pwm`, `noc_fabric`, `pcie_endpoint` and `mlkem` give theirs in their user guides; they are indicative, not sign-off numbers. The cores are verified in simulation (and timing-checked in Vivado) but are not certified or silicon-proven; standard-compliance testing is the integrator's responsibility.

## Support this work
If these cores save you time, please consider supporting further open-source IP development:

[![Support on Ko-fi](https://img.shields.io/badge/Support%20on-Ko--fi-FF5E5B?style=for-the-badge&logo=ko-fi&logoColor=white)](https://ko-fi.com/gatewarelabs)

**[Support on Ko-fi](https://ko-fi.com/gatewarelabs)** - contributions fund new cores.

## Licence
Basic editions: MIT - see [LICENSE](LICENSE). Advanced editions are licensed separately.
