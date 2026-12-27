// Same bench, N = 2.
`timescale 1ns/1ps
module tb_matmul_n2;
    tb_matmul #(.N(2)) t();
endmodule
