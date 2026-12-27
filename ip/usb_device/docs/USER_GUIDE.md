# usb_device - USB 2.0 Full-Speed Device - User Guide

## 1. Overview
A complete full-speed (12 Mbit/s) USB device in plain Verilog: serial line engine, packet engine, control
endpoint 0 with enumeration, and one **bulk OUT** plus one **bulk IN** endpoint (endpoint 1) as byte streams.
It enumerates as a vendor-specific device (class 0xFF), so the host side uses a generic USB library or your own
driver. Everything is set by compile-time parameters.

**Status:** verified in simulation only. It has not been tested on hardware and no USB-IF compliance testing has
been done.

| Module | Function |
|---|---|
| `usb_device` | Top level: transaction handling, endpoint buffers, bus reset and suspend |
| `usb_fs_phy` | D+/D- receiver with digital PLL, NRZI, bit stuffing, SYNC / EOP; transmitter |
| `usb_packet` | PID check, CRC5 check, CRC16 check and generation |
| `usb_ep0` | Standard control requests and descriptors |
| `usb_pkt_fifo` | Buffer with packet commit / rollback (retry without data loss) |

`rtl/` also needs `cdc_sync.v` from the `cdc_sync` core.

## 2. Parameters
| Name | Default | Description |
|---|---|---|
| `TARGET` | "FPGA" | "FPGA" or "ASIC" |
| `CLKS_PER_BIT` | 4 | `clk` frequency / 12 MHz, integer >= 4 (4 = 48 MHz, 5 = 60 MHz, 25 = 300 MHz) |
| `VID`, `PID` | 0000 | **Set your own.** The defaults are placeholders, not an assigned ID |
| `BCD_DEVICE` | 0x0100 | Device release number |
| `EP0_MPS` | 64 | Control endpoint packet size: 8, 16, 32 or 64 |
| `BULK_MPS` | 64 | Bulk packet size: 8, 16, 32 or 64 |
| `OUT_AW`, `IN_AW` | 7 | Buffer size 2**AW bytes; at least `BULK_MPS` |
| `SELF_POWERED` | 0 | Reported in the configuration descriptor and GET_STATUS |
| `MAX_POWER_MA` | 100 | Bus current requested from the host |
| `SUSPEND_BITS` | 36000 | Idle time before `suspended`, in bit times (3 ms) |

## 3. Ports
| Port | Dir | Width | Description |
|---|---|---|---|
| `clk`, `rst` | in | 1 | Clock, synchronous reset (high) |
| `dp_i`, `dn_i` | in | 1 | Line state from the pins (asynchronous, synchronised inside) |
| `dp_o`, `dn_o`, `oe` | out | 1 | Line drivers and their enable |
| `pullup_en` | out | 1 | Enables the 1.5 kohm pull-up on D+ (tells the host a full-speed device is present) |
| `out_valid`, `out_data`, `out_ready` | out/out/in | 1/8/1 | Bulk OUT stream (host to device) |
| `out_last` | out | 1 | Last byte of a USB packet |
| `in_valid`, `in_data`, `in_ready` | in/in/out | 1/8/1 | Bulk IN stream (device to host) |
| `in_last` | in | 1 | With `in_valid`: end the packet at this byte |
| `configured` | out | 1 | The host has selected the configuration |
| `suspended` | out | 1 | No bus activity for `SUSPEND_BITS` |
| `usb_reset` | out | 1 | The host is driving bus reset; address, configuration and buffers are cleared |
| `address` | out | 7 | Assigned device address |
| `frame`, `sof` | out | 11/1 | Last frame number, pulse per start-of-frame |

## 4. Using the streams
* **IN:** data is sent when a full `BULK_MPS` packet is waiting, or when a byte with `in_last` is waiting.
  A short message without `in_last` stays in the buffer and the host gets NAK.
  If the marked message ends exactly on a full packet, a zero-length packet follows automatically.
* **OUT:** bytes appear only after the whole packet passed its CRC check. A damaged packet is never seen and the
  host sends it again. When the buffer cannot hold another packet, the host gets NAK and retries.
  A zero-length OUT packet produces nothing on the stream.

## 5. Connecting the pins
Use 3.3 V I/O. `dp_i/dn_i`, `dp_o/dn_o` and `oe` map to one bidirectional buffer per line:
```verilog
assign usb_dp = oe ? dp_o : 1'bz;   assign dp_i = usb_dp;
assign usb_dn = oe ? dn_o : 1'bz;   assign dn_i = usb_dn;
assign usb_pu = pullup_en ? 1'b1 : 1'bz;   // through 1.5 kohm to D+
```
The board must provide the series resistors, ESD protection and pull-up required by the USB electrical
specification. FPGA pins are not certified USB drivers; an external full-speed transceiver is the safer choice.

```verilog
usb_device #(.CLKS_PER_BIT(4), .VID(MY_VID), .PID(MY_PID)) u_usb (
    .clk(clk48), .rst(rst), .dp_i(dp_i), .dn_i(dn_i), .dp_o(dp_o), .dn_o(dn_o), .oe(oe), .pullup_en(pullup_en),
    .out_valid(rx_valid), .out_data(rx_data), .out_last(rx_last), .out_ready(rx_ready),
    .in_valid(tx_valid), .in_data(tx_data), .in_last(tx_last), .in_ready(tx_ready),
    .configured(configured), .suspended(suspended), .usb_reset(), .address(), .frame(), .sof());
```

## 6. Control requests
Answered: GET_DESCRIPTOR (device, configuration), SET_ADDRESS, SET_CONFIGURATION, GET_CONFIGURATION,
GET_STATUS, CLEAR_FEATURE / SET_FEATURE (ENDPOINT_HALT), GET_INTERFACE, SET_INTERFACE (alternate setting 0).
Everything else, including string, class and vendor requests and any request with a host-to-device data stage,
gets STALL.

## 7. Timing
| Item | Value |
|---|---|
| Clock | `CLKS_PER_BIT` x 12 MHz, accuracy within the USB full-speed limit of +/-0.25 % |
| Response delay after a host packet | 2.75 .. 3.62 bit times measured in simulation |
| Bus reset detected after | 2.5 us of SE0 |

## 8. Verification
`tb/tb_usb_device.v` contains a behavioural host written from the USB 2.0 specification, with its own CRC, NRZI,
bit stuffing and packet decoder. It runs two instances, at 48 MHz and 300 MHz, with the host bit rate 0.25 %
slow and fast and 8 ns skew between D+ and D-. It checks:

* enumeration (including multi-packet and zero-length-packet cases with `EP0_MPS = 8`), SOF, STALL of
  unsupported requests;
* no response to a bad CRC5, bad CRC16, bad PID, bit stuffing error, oversized packet or another address;
* bulk OUT and IN with data toggles, repeated packets, lost and damaged ACKs, NAK when empty or full, halt;
* suspend, resume and bus reset;
* that every device response starts 2 .. 7.5 bit times after the host's packet.

The simulations use `BULK_MPS = 64`; the smaller bulk packet sizes have not been simulated.

```
python scripts/run_tests.py usb_device
python scripts/run_tests.py --target ASIC usb_device
```

## 9. Limitations
* Full speed only (no low speed, no high speed). The advanced edition adds high speed.
* One configuration, one interface, one bulk OUT and one bulk IN endpoint. No interrupt or isochronous endpoints.
* No string descriptors, no class or vendor requests, no remote wakeup.
* VBUS is not monitored. Self-powered designs must hold `rst` while VBUS is absent, so the pull-up is off.
* Zero-length OUT packets are not reported.

## Performance and size
**Throughput (simulation):** bulk IN moved 1.24 MB/s in the testbench, which sends no start-of-frame packets. On a
real bus the frame structure limits full-speed bulk to 19 packets of 64 bytes per millisecond, 1.216 MB/s, and the
host decides how many it actually asks for.

**Clock:** the serial pins need a clock that is a multiple of 12 MHz and at least 48 MHz. Place and route in
Vivado 2026.2, out of context, default parameters except `CLKS_PER_BIT`:

| Part | Top level | Clock | Setup slack | Hold slack | LUT | FF | Block RAM |
|---|---|---|---|---|---|---|---|
| xc7a35t-1 | `CLKS_PER_BIT = 4` | 48 MHz | +12.03 ns | +0.094 ns | 479 | 474 | 1 |
| xc7a35t-1 | `CLKS_PER_BIT = 5` | 60 MHz | +7.23 ns | +0.100 ns | 489 | 477 | 1 |
| xcau10p-2 | `CLKS_PER_BIT = 4` | 48 MHz | +17.59 ns | +0.014 ns | 519 | 492 | 0 |
| xcau10p-2 | `CLKS_PER_BIT = 5` | 60 MHz | +12.81 ns | +0.048 ns | 522 | 495 | 0 |

Positive slack means the clock is met. Pin input and output delays are not constrained in these runs, and no ASIC
synthesis or timing has been done.

## FPGA and ASIC target
`TARGET` selects the FPGA or ASIC version of the input synchroniser (`cdc_sync`). The buffers are plain
single-clock RAMs with no reset and no initial values; for ASIC, map them to your RAM macro or let them become
flip-flops. Run `python scripts/run_tests.py --target ASIC usb_device` to repeat the tests in ASIC mode.

<!-- perf:begin -->
## Performance

Measured with Vivado 2026.2, out-of-context, post-route, on xcau10p-ffvb676-2-e (Artix UltraScale+, speed grade -2), default parameters, 300 MHz constraint.

![Performance of usb_device](fig_performance.svg)

| LUT | FF | DSP | BRAM | WNS (ns) | Est. Fmax |
|---:|---:|---:|---:|---:|---:|
| 523 | 492 | 0 | 0 | +0.436 | 345 MHz |

Timing is **met** at 300 MHz. Numbers change with the parameters, the part and the tool version; re-run `vivado/synth_ooc.tcl` for your configuration.

### Simulated waveform

Taken from this core's own testbench (Icarus Verilog), busiest 36-clock window:

![Waveform of usb_device](fig_waveform.svg)

<!-- perf:end -->
