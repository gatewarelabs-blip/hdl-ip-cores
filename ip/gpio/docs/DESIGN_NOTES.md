# gpio - Design notes

Survey date: 25 December 2026. It was a web search of public pages, not an exhaustive review of the market or a
patent search. "Not found" means not found in the sources listed, nothing stronger.

## What exists
* AMD AXI GPIO (PG144): 1 or 2 channels up to 32 bits, direction control, optional interrupt.
* OpenTitan GPIO: edge interrupts and a per-input filter that needs 16 stable clocks.
* Timestamped capture is usually done with timers or, on the RP2040, with its programmable I/O blocks.

## What this core adds
An **edge recorder**: each clock with an enabled edge stores all pins and a clock count (16 entries by default).
Students can measure button bounce or decode a slow protocol without a logic analyser. We did not find this in the
GPIO cores above. There is no noise filter; OpenTitan is better there.

## What is measured
Test: the recorded pin values and clock spacing equal the driven ones exactly (10 and 7 clocks), plus overflow,
pop-on-read and flush. `LOG_DEPTH = 0` removes the recorder; see the guide for its area.
Area and clock speed are in the Performance section of the user guide.

## Patents
No patent search was done for this feature. The technique is a long-established one, as far as we know; that is not legal advice.

## Sources
* [AXI GPIO PG144](https://docs.amd.com/r/en-US/pg144-axi-gpio)
* [OpenTitan GPIO](https://opentitan.org/book/hw/ip/gpio/index.html)
* [Timestamp peripherals on RP2040 (Columbia)](https://www.cs.columbia.edu/~sedwards/papers/hui2023timestamp.pdf)
