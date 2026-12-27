# watchdog - Design notes

Survey date: 25 December 2026. It was a web search of public pages, not an exhaustive review of the market or a
patent search. "Not found" means not found in the sources listed, nothing stronger.

## What exists
* OpenTitan `aon_timer`: two thresholds (bark, bite), configuration lock, pause in sleep; its documentation as
  searched shows no window.
* Automotive practice (AUTOSAR Watchdog Manager) supervises program flow with checkpoints in software and can report
  which supervised entity expired after a restart. IEC 61508 guidance rates time plus logical supervision highly.

## What this core adds
A **flight recorder** in hardware: software writes a CHECKPOINT number as it goes; when the watchdog fires, the
core keeps that number, the count and the number of expiries across the reset. A student reads "it hung after
checkpoint 7". The idea comes from program-flow supervision; we did not find it built into the open watchdog above.
It does not check checkpoint order, so it is a debugging aid, not a safety mechanism.

## What is measured
Test: checkpoint, count and expiry total survive a reset driven by the watchdog itself, while the live CHECKPOINT register is cleared.
Area and clock speed are in the Performance section of the user guide.

## Patents
No patent search was done for this feature. The technique is a long-established one, as far as we know; that is not legal advice.

## Sources
* [OpenTitan AON timer](https://opentitan.org/book/hw/ip/aon_timer/)
* [AUTOSAR Watchdog Manager](https://www.autosar.org/fileadmin/standards/R23-11/CP/AUTOSAR_CP_SWS_WatchdogManager.pdf)
* [Analog Devices on IEC 61508 watchdogs](https://www.analog.com/en/resources/analog-dialogue/articles/improving-industrial-functional-safety-part-4.html)
