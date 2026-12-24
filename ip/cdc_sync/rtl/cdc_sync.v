// -----------------------------------------------------------------------------
// cdc_sync : N-stage flip-flop synchronizer for quasi-static or Gray-coded
//            signals crossing into the `clk` domain.
//
//  * ASYNC_REG keeps all stages in the same slice and disables optimisation
//    across them in Vivado (required for a valid MTBF).
//  * Do NOT use for multi-bit buses unless they are Gray coded / one-hot.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module cdc_sync #(
    parameter W      = 1,
    parameter STAGES = 2          // >= 2
) (
    input  wire         clk,
    input  wire [W-1:0] d,
    output wire [W-1:0] q
);
    (* ASYNC_REG = "TRUE", SHREG_EXTRACT = "NO" *)
    reg [W*STAGES-1:0] sr = {W*STAGES{1'b0}};

    always @(posedge clk)
        sr <= {sr[W*(STAGES-1)-1:0], d};

    assign q = sr[W*STAGES-1 -: W];
endmodule
