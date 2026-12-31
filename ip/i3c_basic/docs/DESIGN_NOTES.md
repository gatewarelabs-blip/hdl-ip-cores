# i3c_basic design notes

## Sources
MIPI I3C Basic v1.2, public release edition with Errata 01. No members-only material.

## Structure
* **Target**: oversampled. SCL and SDA pass through two flip-flops; START, STOP and edges are decoded in the `clk` domain.
  One state machine counts SCL rising edges within a word and changes SDA on falling edges. No SCL clock domain, so
  no clock-tree or CDC constraints on the bus clock. The price is a fast `clk` for compliant data turnaround.
* **Controller**: a bit engine (bit, START, repeated START, STOP, pattern) under a sequencer. SCL is a registered output.
  Each command starts START or repeated START, 7'h7E/W, which ends any open command code.

## Choices worth knowing
* The controller captures SDA with the same clock edge that raises SCL: the value was set up during SCL low. This lets it
  drive SDA low in that same cycle for the write-ACK and read T-bit hand-overs, so the line never floats high between the
  target releasing and the controller holding it. The capture is a single flip-flop and relies on the bus timing being met.
* After a refused or served interrupt that collided with a command, the controller continues with a repeated START. A
  repeated-START header cannot be arbitrated, so a target that keeps asking cannot starve the command.
* A target that already has an address still tracks ENTDAA mode, because 7'h7E/R is legal then and must not be taken for
  a bus error.

## Prior work
Other I3C implementations exist, open (for example CHIPS Alliance i3c-core, OpenTitan) and commercial. This edition
claims no feature as unique. It aims to be small, self-contained and usable without software.

## Exports and IP
I3C carries no cryptography. Patent terms: see the user guide.
