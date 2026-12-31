# fpu design notes

Pipeline, one stage per line, all sharing one clock enable:

1. unpack and classify (subnormals get exponent 1 and a clear hidden bit);
2. order the operands by magnitude (adder); first multiplier register;
3. align the smaller operand, OR-ing the shifted-out bits into the lowest of three extra bits;
4. add or subtract;
5. select adder or multiplier result as `(magnitude, exponent of the top bit)`;
6. count leading zeros;
7. shift left to normalise, or right for results below the normal range;
8. round and pack.

Adder and multiplier share stages 6 to 8, so there is one rounder. The rounded result is formed as
`{exponent - smallest, significand} + increment`, which lets a rounding carry move into the exponent (and from the
largest subnormal to the smallest normal) without extra logic. The multiplier is a plain `*` with registers around
it, so Vivado maps it onto DSP blocks and an ASIC flow onto a multiplier.
