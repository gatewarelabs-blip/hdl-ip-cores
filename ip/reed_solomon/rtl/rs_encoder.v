// -----------------------------------------------------------------------------
// rs_encoder (BASIC) : systematic Reed-Solomon encoder RS(NS, NS-2T) over GF(2^M).
//
//  * 1 symbol per clock, serial LFSR with 2T constant GF multipliers
//    (constants are computed at elaboration from POLY / T / FCR - no tables).
//  * Generator g(x) = prod_{i=0}^{2T-1} (x - alpha^(FCR+i)), alpha = 2 (x),
//    field polynomial POLY (e.g. 285 = 0x11D for GF(256)).
//  * Shortened codes: any NS <= 2^M-1 (K = NS - 2T data symbols per block).
//  * Output = K data symbols followed by 2T parity symbols, contiguous.
//    `in_ready` is low while the parity symbols are shifted out.
//  * Output is registered; latency = 1 clock.
//
//  BASIC version: T and NS are compile-time parameters. The ADVANCED version
//  takes the error capability t and the block length as run-time inputs.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module rs_encoder #(
    parameter TARGET = "FPGA",
    parameter M    = 8,
    parameter POLY = 285,
    parameter T    = 8,
    parameter NS   = 204,
    parameter FCR  = 0
) (
    input  wire         clk,
    input  wire         rst,

    input  wire         in_valid,
    input  wire [M-1:0] in_data,
    output wire         in_ready,

    output reg          out_valid,
    output reg  [M-1:0] out_data,
    output reg          out_first,
    output reg          out_last
);
    localparam NP  = 2 * T;
    localparam K   = NS - NP;
    localparam ORD = (1 << M) - 1;
    localparam [M-1:0] PL = POLY;
    localparam CW  = $clog2(NS + 1);

    function [M-1:0] gmul;
        input [M-1:0] a, b;
        integer i; reg [M-1:0] r, x;
        begin
            r = 0; x = a;
            for (i = 0; i < M; i = i + 1) begin
                if (b[i]) r = r ^ x;
                x = {x[M-2:0], 1'b0} ^ (x[M-1] ? PL : {M{1'b0}});
            end
            gmul = r;
        end
    endfunction

    function [M-1:0] aexp;
        input integer e;
        integer i, ee; reg [M-1:0] r;
        begin
            ee = e % ORD; if (ee < 0) ee = ee + ORD;
            r = 1;
            for (i = 0; i < ee; i = i + 1) r = gmul(r, 2);
            aexp = r;
        end
    endfunction

    // coefficients g_0 .. g_{2T-1} of the (monic) generator polynomial
    function [NP*M-1:0] gen_coefs;
        input dummy;
        integer i, j; reg [(NP+1)*M-1:0] g; reg [M-1:0] a;
        begin
            g = 0; g[M-1:0] = 1;
            for (i = 0; i < NP; i = i + 1) begin
                a = aexp(FCR + i);
                for (j = i + 1; j >= 0; j = j - 1)
                    g[j*M +: M] = ((j > 0) ? g[(j-1)*M +: M] : {M{1'b0}}) ^ gmul(a, g[j*M +: M]);
            end
            gen_coefs = g[NP*M-1:0];
        end
    endfunction

    localparam [NP*M-1:0] GC = gen_coefs(1'b0);

    reg [NP*M-1:0] par;
    reg            par_phase;                 // 1 while parity is being emitted
    reg [CW-1:0]   cnt;

    assign in_ready = ~par_phase;

    wire [M-1:0] fb = in_data ^ par[(NP-1)*M +: M];

    integer i;
    always @(posedge clk) begin
        out_valid <= 1'b0;
        if (rst) begin
            par <= 0; par_phase <= 1'b0; cnt <= 0;
            out_first <= 1'b0; out_last <= 1'b0; out_data <= 0;
        end else if (!par_phase) begin
            if (in_valid) begin
                par[M-1:0] <= gmul(GC[M-1:0], fb);
                for (i = 1; i < NP; i = i + 1)
                    par[i*M +: M] <= par[(i-1)*M +: M] ^ gmul(GC[i*M +: M], fb);
                out_valid <= 1'b1;
                out_data  <= in_data;
                out_first <= (cnt == 0);
                out_last  <= 1'b0;
                if (cnt == K - 1) begin cnt <= 0; par_phase <= 1'b1; end
                else cnt <= cnt + 1'b1;
            end
        end else begin
            out_valid <= 1'b1;
            out_data  <= par[(NP-1)*M +: M];
            out_first <= 1'b0;
            out_last  <= (cnt == NP - 1);
            par       <= par << M;
            if (cnt == NP - 1) begin cnt <= 0; par_phase <= 1'b0; end
            else cnt <= cnt + 1'b1;
        end
    end
endmodule
