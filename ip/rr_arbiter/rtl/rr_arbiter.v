// -----------------------------------------------------------------------------
// rr_arbiter : N-way round-robin arbiter, combinational grant, one-hot output.
//
//  * Classic dual-priority-encoder structure (masked + unmasked) using
//    carry-chain friendly `x & -x` lowest-bit isolation: no loops, no
//    multiplexers, ~2N LUTs and a short path, scales to wide N.
//  * Fair: a requester that keeps `req` asserted is granted within N-1 other
//    grants.
//  * `advance` moves the priority pointer past the current grant (tie it to
//    the downstream "grant accepted / beat transferred" strobe, or to 1'b1).
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module rr_arbiter #(
    parameter TARGET = "FPGA",
    parameter N = 4                     // >= 2
) (
    input  wire         clk,
    input  wire         rst,
    input  wire [N-1:0] req,
    input  wire [N-1:0] cfg_en,         // run-time: 1 = requester participates
    input  wire         cfg_fixed,      // run-time: 1 = fixed priority (index 0 highest), 0 = round-robin
    input  wire         advance,
    output wire [N-1:0] grant,          // one-hot (or zero if no request)
    output wire         grant_valid
);
    reg  [N-1:0] mask;                  // requesters above the last grant

    wire [N-1:0] req_e     = req & cfg_en;
    wire [N-1:0] req_m     = req_e & mask;
    wire [N-1:0] gnt_m     = req_m & (~req_m + 1'b1);
    wire [N-1:0] gnt_u     = req_e & (~req_e + 1'b1);

    assign grant       = (|req_m && !cfg_fixed) ? gnt_m : gnt_u;
    assign grant_valid = |req_e;

    wire [N:0] thermo = {grant, 1'b0} - 1'b1;   // ones at and below granted bit

    always @(posedge clk) begin
        if (rst)
            mask <= {N{1'b1}};
        else if (advance && grant_valid)
            mask <= ~thermo[N-1:0];
    end
endmodule
