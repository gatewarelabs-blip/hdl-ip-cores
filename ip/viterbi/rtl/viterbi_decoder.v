// -----------------------------------------------------------------------------
// viterbi_decoder : fully parallel soft/hard-decision Viterbi decoder,
//                   rate 1/2 mother code, constraint length K (default 7).
//
//  * 2^(K-1) add-compare-select units -> one trellis step (= one decoded bit)
//    per clock, no stalls, no external memory.
//  * Survivor management by register exchange: DEPTH bits per state, output
//    taken from state 0 after DEPTH symbols. No traceback logic, constant low
//    latency (DEPTH-1 symbols). DEPTH >= 5*K for rate 1/2, >= 8*K advised for
//    punctured rates.
//  * Path metrics use modulo (two's-complement) normalisation: no rescaling or
//    min-search logic. PMW is derived from K and SW.
//  * Soft inputs: SW bits, 0 = most reliable '0', 2^SW-1 = most reliable '1'
//    (SW = 1 gives hard decision). Erasure flags (in_e0 / in_e1) zero the
//    branch metric of that code bit: use them for depuncturing
//    (2/3, 3/4, 5/6, 7/8 ...) - insert the erasures where punctured bits were.
//  * Initial state is assumed 0 (paths from other states start penalised).
//  * Matches conv_encoder (same K, G0, G1, OUT_INV). BASIC version: everything is a
//    compile-time parameter. The ADVANCED version takes the generators, inversion,
//    constraint length and decision delay as run-time inputs. Decoded bit n appears
//    DEPTH-1 valid symbols after code symbol n; to get the last bits of a block
//    out, append >= DEPTH-1 more symbols (e.g. the K-1 tail + erasures / zeros).
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module viterbi_decoder #(
    parameter TARGET = "FPGA",
    parameter K       = 7,
    parameter G0      = 121,                 // 8'o171
    parameter G1      = 91,                  // 8'o133
    parameter OUT_INV = 0,
    parameter SW      = 3,
    parameter DEPTH   = 64
) (
    input  wire          clk,
    input  wire          rst,
    input  wire          in_valid,
    input  wire [SW-1:0] in_s0,
    input  wire [SW-1:0] in_s1,
    input  wire          in_e0,              // erasure of code bit 0
    input  wire          in_e1,
    output reg           out_valid,
    output wire          out_bit
);
    localparam NSTATE = 1 << (K - 1);
    localparam [K-1:0] P0 = G0;
    localparam [K-1:0] P1 = G1;
    localparam MAXS   = (1 << SW) - 1;
    localparam BMMAX  = 2 * MAXS;
    localparam BMW    = SW + 1;
    localparam PMW    = $clog2(K * BMMAX + 1) + 2;
    localparam [PMW-1:0] PENALTY = BMMAX * (K - 1);
    localparam CW = $clog2(DEPTH + 1);

    // ---------------- branch metrics ----------------
    wire [BMW-1:0] d0_0 = in_e0 ? {BMW{1'b0}} : in_s0;
    wire [BMW-1:0] d0_1 = in_e0 ? {BMW{1'b0}} : (MAXS - in_s0);
    wire [BMW-1:0] d1_0 = in_e1 ? {BMW{1'b0}} : in_s1;
    wire [BMW-1:0] d1_1 = in_e1 ? {BMW{1'b0}} : (MAXS - in_s1);
    wire [4*BMW-1:0] bm_all = { d0_1 + d1_1,      // code {c1,c0} = 11
                                d0_0 + d1_1,      //               10
                                d0_1 + d1_0,      //               01
                                d0_0 + d1_0 };    //               00

    // ---------------- ACS array ----------------
    reg [NSTATE*PMW-1:0] pm;
    reg [DEPTH-1:0]      surv [0:NSTATE-1];
    reg [CW-1:0]         cnt;

    genvar n;
    generate
        for (n = 0; n < NSTATE; n = n + 1) begin : g_acs
            localparam [K-2:0] NSV = n;
            localparam [K-1:0] R0  = {NSV, 1'b0};        // register contents, dropped bit = 0
            localparam [K-1:0] R1  = {NSV, 1'b1};
            localparam [1:0]   C0  = { (^(P1 & R0)) ^ OUT_INV[1], (^(P0 & R0)) ^ OUT_INV[0] };
            localparam [1:0]   C1  = { (^(P1 & R1)) ^ OUT_INV[1], (^(P0 & R1)) ^ OUT_INV[0] };
            localparam integer S0  = {NSV[K-3:0], 1'b0};  // predecessor states
            localparam integer S1  = {NSV[K-3:0], 1'b1};
            localparam         U   = NSV[K-2];            // input bit that leads here

            wire [PMW-1:0] a0 = pm[S0*PMW +: PMW] + bm_all[C0*BMW +: BMW];
            wire [PMW-1:0] a1 = pm[S1*PMW +: PMW] + bm_all[C1*BMW +: BMW];
            wire [PMW-1:0] df = a1 - a0;
            wire           sel = df[PMW-1];              // a1 < a0 (modulo compare)

            always @(posedge clk) begin
                if (rst) begin
                    pm[n*PMW +: PMW] <= (n == 0) ? {PMW{1'b0}} : PENALTY;
                    surv[n]          <= {DEPTH{1'b0}};
                end else if (in_valid) begin
                    pm[n*PMW +: PMW] <= sel ? a1 : a0;
                    surv[n]          <= {(sel ? surv[S1][DEPTH-2:0] : surv[S0][DEPTH-2:0]), U};
                end
            end
        end
    endgenerate

    assign out_bit = surv[0][DEPTH-1];

    always @(posedge clk) begin
        if (rst) begin
            cnt <= 0; out_valid <= 1'b0;
        end else begin
            out_valid <= 1'b0;
            if (in_valid) begin
                if (cnt >= DEPTH - 1) out_valid <= 1'b1;
                else cnt <= cnt + 1'b1;
            end
        end
    end
endmodule
