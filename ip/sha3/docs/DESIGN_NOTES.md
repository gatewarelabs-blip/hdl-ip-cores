# sha3 design notes

- `keccak_round` is one combinational round (theta, rho, pi, chi, iota) on the 1600-bit state, lane (x,y) at
  `64*(x+5y)`. It is written as one procedural block so that chained rounds also simulate quickly.
- There is no input buffer: each message word is XORed straight into its lane, so the core is state plus
  control. The padding suffix (0x06 or 0x1F) and the final 0x80 are XORed in the same way; when both land on the
  same byte they merge as FIPS 202 requires.
- A message that ends exactly on a block boundary needs one extra block holding only padding (state `PAD`).
- The state is cleared after the last output word.
