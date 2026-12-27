# intc - Design notes

Survey date: 25 December 2026. It was a web search of public pages, not an exhaustive review of the market or a
patent search. "Not found" means not found in the sources listed, nothing stronger.

## What exists
* AMD AXI INTC (PG099): up to 32 inputs, edge or level, fast interrupt mode, nesting. Clearly more capable.
* RISC-V PLIC and CLIC: priorities, preemption and vectoring.

## What this core adds
An **OVERRUN** register: it shows that an edge source fired again while still pending, so two events were handled as
one. That is the usual "my handler is too slow" bug. We did not check the PLIC specification for an equivalent, so
no uniqueness is claimed.

A per-source latency measurement was considered and **not built** because of the patents below.

## What is measured
Test: no flag for a single edge or a level source, flag for a second edge, clear by writing 1.
Area and clock speed are in the Performance section of the user guide.

## Patents
US 9009368 ("Interrupt latency performance counters") and US 11966471 ("Interrupt latency and interval tracking") showed up in the search; claims not analysed. Avoid adding latency measurement here without legal advice.

## Sources
* [AXI INTC PG099](https://docs.amd.com/v/u/en-US/pg099-axi-intc)
* [CV32RT / CLIC](https://arxiv.org/pdf/2311.08320)
* [vCLIC](https://arxiv.org/pdf/2410.07798)
* [US 9009368](https://image-ppubs.uspto.gov/dirsearch-public/print/downloadPdf/9009368)
