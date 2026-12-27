// Same bench, N = 8.
`timescale 1ns/1ps
module tb_matmul_n8;
    tb_matmul #(.N(8)) t();
endmodule
