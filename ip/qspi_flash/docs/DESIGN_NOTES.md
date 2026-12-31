# qspi_flash design notes

- `qspi_phy` does one transaction: command, address, mode byte, dummy clocks, data, each optional, on 1, 2 or
  4 lanes. It can hold CS# low afterwards so more data can be clocked (used by the advanced edition).
- Output pins are registers. Inputs pass through one register and are used one full SCK period after the edge
  that launched them; `RX_DELAY` shifts the sample point by whole clk cycles.
- Start-up: 8 clocks with CS# high, then 10 clocks of ones on four lanes and 20 on two lanes (leaves quad or
  dual continuous-read mode, in 3- or 4-byte addressing), then resume (7Ah), then poll until not busy. This
  covers a reset of the FPGA while the flash stayed powered.
- An SR1 value of FFh at start-up is taken to mean that nothing is connected.

## Why this core

The small open XIP controllers we read before writing it leave program and erase to software that drives the
pins by hand, which is awkward when that software is itself running from the flash. Here the whole sequence is
in hardware and reads are held off until the device is ready. It is not smaller or faster than those cores as
a plain reader, and it has not been proven on hardware as several of them have.
