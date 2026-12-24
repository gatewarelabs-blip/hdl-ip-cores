// -----------------------------------------------------------------------------
// cdc_sync : N-stage flip-flop synchronizer for quasi-static or Gray-coded
//            signals crossing into the `clk` domain.
//
//  * TARGET = "FPGA": ASYNC_REG keeps all stages in the same slice and disables
//    optimisation across them in Vivado (required for a valid MTBF); the flops have
//    a defined power-up value INIT.
//  * TARGET = "ASIC": plain flops, no vendor attributes, no power-up value (silicon
//    has none); the chain is flushed after STAGES clocks. Place and constrain the
//    stages together in the back end (same row, no logic in between; mark the
//    first stage as a synchroniser cell / set a max-delay between stages).
//  * Do NOT use for multi-bit buses unless they are Gray coded / one-hot.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module cdc_sync #(
    parameter TARGET = "FPGA",     // "FPGA" or "ASIC"
    parameter W      = 1,
    parameter STAGES = 2,          // >= 2
    parameter [W-1:0] INIT = {W{1'b0}}   // FPGA power-up value of every stage
) (
    input  wire         clk,
    input  wire [W-1:0] d,
    output wire [W-1:0] q
);
    generate
        if (TARGET == "ASIC") begin : g_asic
            reg [W*STAGES-1:0] sr;
            always @(posedge clk) sr <= {sr[W*(STAGES-1)-1:0], d};
            assign q = sr[W*STAGES-1 -: W];
        end else begin : g_fpga
            (* ASYNC_REG = "TRUE", SHREG_EXTRACT = "NO" *)
            reg [W*STAGES-1:0] sr = {STAGES{INIT}};
            always @(posedge clk) sr <= {sr[W*(STAGES-1)-1:0], d};
            assign q = sr[W*STAGES-1 -: W];
        end
    endgenerate
endmodule
