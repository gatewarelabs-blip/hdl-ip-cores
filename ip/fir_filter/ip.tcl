set IP_TOP fir_filter
set IP_TB  "tb_fir_filter"
# nonzero coefficients so the filter is not optimised away during synthesis
set IP_GENERICS [list N=16 W=16 CW=16 OUT_W=16 SHIFT=15 "COEFFS=256'h022e07130cb3131b1a6222bb2c8a389c389c2c8a22bb1a62131b0cb30713022e"]
