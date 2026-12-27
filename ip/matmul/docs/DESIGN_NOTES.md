# matmul basic - design notes

## Structure
Weight-stationary: PE(k,j) holds B[k][j]. Lane k of an A row enters k clocks late, partial sums move down one PE per
clock, and column j is delayed N-1-j clocks so a whole row of C appears at once. Rows are admitted only while the
output FIFO has room, so there is no array-wide stall signal.

## Prior work
Small INT8 systolic arrays with AXI-Stream are common as open source; this edition is a clean, tested starting point,
not a new idea. Seen in a web search (descriptions from search results, code not reviewed):
[Tuan-Bach/int8-systolic-accelerator](https://github.com/Tuan-Bach/int8-systolic-accelerator),
[eisenshurei/axi-systolic-gemm](https://github.com/eisenshurei/axi-systolic-gemm),
[Shubham19-bit/systolic-array-accelerator](https://github.com/Shubham19-bit/systolic-array-accelerator).
No third-party code was copied.
