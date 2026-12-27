# timer - Design notes

Survey date: 25 December 2026. It was a web search of public pages, not an exhaustive review of the market or a
patent search. "Not found" means not found in the sources listed, nothing stronger.

## What exists
Vendor and microcontroller timers commonly provide prescaler, reload, compare and input capture; several have
dedicated pulse measurement modes. This was not surveyed in depth.

## What this core adds
**Interval statistics** on the capture input: last, shortest and longest gap between rising edges, in clocks,
updated in hardware. Jitter or a missed pulse is visible without catching each event in software. This is a common
function of bench frequency counters, so it is a convenience, not a new idea.

## What is measured
Test: after 40 pulses with random spacing, INTERVAL, INT_MIN and INT_MAX equal the values the test bench drove.
Area and clock speed are in the Performance section of the user guide.

## Patents
A granted US patent, 11966471, is titled "Interrupt latency and interval tracking". We have not analysed its claims. This core measures gaps on an external pin, not interrupts, and keeps generic minimum / maximum values; have it checked before commercial use in that area.

## Sources
* [US 11966471](https://image-ppubs.uspto.gov/dirsearch-public/print/downloadPdf/11966471)
