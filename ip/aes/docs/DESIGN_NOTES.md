# aes (basic) - design notes
The basic edition is deliberately minimal: the textbook iterative AES-128 of FIPS 197, one round per clock, for learning
and small designs. **It is not claimed to be novel or better than other open-source AES cores.** Its points are a plain
valid/ready interface, the same code for FPGA and ASIC, and a self-checking testbench against an independent model.
Source: [FIPS 197](https://csrc.nist.gov/pubs/fips/197/final). No patent review has been done.
