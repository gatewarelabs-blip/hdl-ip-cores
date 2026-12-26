# pwm - Design notes

Survey date: 25 December 2026. It was a web search of public pages, not an exhaustive review of the market or a
patent search. "Not found" means not found in the sources listed, nothing stronger.

## What exists
* OpenTitan PWM: shared phase counter with hardware blink and "heartbeat".
* ESP32 LEDC: hardware fading.
* STM32: resolution enhancement by dithering is documented by ST (application note AN4507 and a demo package).

## What this core adds
**Fractional duty**: 4 extra bits per channel by adding one step in FRAC of every 16 periods. At 100 MHz and
20 kHz a plain counter gives about 12 bits; dithering adds up to 4 bits of *average* resolution, with ripple at
1/16 of the PWM frequency. Dithering is well known (see ST); it is offered here because small open cores often omit
it, which we have not verified. It has no fade or blink: OpenTitan and ESP32 are better there.

## What is measured
Test: over 16 periods the high time is exactly `(16*DUTY + FRAC)` steps, for 12 random settings in both alignments.
Area and clock speed are in the Performance section of the user guide.

## Patents
No patent search was done for this feature. The technique is a long-established one, as far as we know; that is not legal advice.

## Sources
* [ST X-CUBE-PWM-DITHR](https://www.st.com/en/embedded-software/x-cube-pwm-dithr.html)
* [OpenTitan PWM](https://opentitan.org/book/hw/ip/pwm/doc/theory_of_operation.html)
* [ESP32 LEDC](https://docs.espressif.com/projects/esp-idf/en/v5.5.1/esp32h2/api-reference/peripherals/ledc.html)
