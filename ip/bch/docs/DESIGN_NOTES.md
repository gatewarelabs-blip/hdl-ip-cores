# bch (basic) - design notes
Double-error-correcting BCH, bit serial. For t = 2 the error locator has a closed form (Peterson's method), so the decoder
needs no Berlekamp-Massey solver and no field inversion, and the generator polynomial is computed at elaboration from the
field polynomial. These are long-established textbook techniques and **no novelty is claimed**. A more general open-source
core to compare with is [russdill/bch_verilog](https://github.com/russdill/bch_verilog). No patent review has been done.
