// -----------------------------------------------------------------------------
// aes_encrypt : AES-128 block encryption (FIPS 197), iterative, one round per clock,
//               round keys expanded on the fly (no key RAM).
//
//  * Load a key with key_valid (accepted when key_ready); it is kept until replaced.
//  * A block is accepted when s_valid & s_ready; the result appears 10 clocks later on
//    m_data with m_valid, and is held until m_ready.
//  * Byte order as in FIPS 197: data[127:120] is the first byte.
//  * Throughput: one block per 11 clocks.
//  * Not hardened against side-channel attacks.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module aes_encrypt #(
    parameter TARGET = "FPGA"            // "FPGA" or "ASIC": the logic is identical (LUT / gate S-boxes, flip-flops)
) (
    input  wire         clk,
    input  wire         rst,

    input  wire         key_valid,
    input  wire [127:0] key,
    output wire         key_ready,

    input  wire         s_valid,
    input  wire [127:0] s_data,
    output wire         s_ready,

    output reg          m_valid,
    output reg  [127:0] m_data,
    input  wire         m_ready
);
    reg [127:0] key_r, state, rk;
    reg [3:0]   round;                   // 1 .. 10 while busy
    reg [7:0]   rcon;
    reg         busy, have_key;

    assign key_ready = !busy;
    assign s_ready   = !busy && have_key && !key_valid && (!m_valid || m_ready);

    function [7:0] xt;
        input [7:0] a;
        xt = {a[6:0], 1'b0} ^ (a[7] ? 8'h1b : 8'h00);
    endfunction

    function [31:0] mixcol;
        input [31:0] c;
        reg [7:0] a0, a1, a2, a3;
        begin
            {a0, a1, a2, a3} = c;
            mixcol = {xt(a0) ^ xt(a1) ^ a1 ^ a2 ^ a3,
                      a0 ^ xt(a1) ^ xt(a2) ^ a2 ^ a3,
                      a0 ^ a1 ^ xt(a2) ^ xt(a3) ^ a3,
                      xt(a0) ^ a0 ^ a1 ^ a2 ^ xt(a3)};
        end
    endfunction

    // ---- data path: SubBytes, ShiftRows, MixColumns ----
    wire [127:0] sub, shifted, mixed;
    genvar i;
    generate
        for (i = 0; i < 16; i = i + 1) begin : g_sb
            aes_sbox u (.a(state[127 - 8*i -: 8]), .y(sub[127 - 8*i -: 8]));
        end
        for (i = 0; i < 16; i = i + 1) begin : g_sr
            assign shifted[127 - 8*i -: 8] = sub[127 - 8*((i + 4*(i % 4)) % 16) -: 8];
        end
        for (i = 0; i < 4; i = i + 1) begin : g_mc
            assign mixed[127 - 32*i -: 32] = mixcol(shifted[127 - 32*i -: 32]);
        end
    endgenerate

    // ---- key schedule: next round key from the current one ----
    wire [31:0] rot = {rk[23:0], rk[31:24]};
    wire [31:0] ks;
    generate
        for (i = 0; i < 4; i = i + 1) begin : g_ks
            aes_sbox u (.a(rot[31 - 8*i -: 8]), .y(ks[31 - 8*i -: 8]));
        end
    endgenerate
    wire [31:0]  n0 = rk[127:96] ^ ks ^ {rcon, 24'd0};
    wire [31:0]  n1 = rk[95:64] ^ n0;
    wire [31:0]  n2 = rk[63:32] ^ n1;
    wire [31:0]  n3 = rk[31:0]  ^ n2;
    wire [127:0] rk_next = {n0, n1, n2, n3};

    wire accept = s_valid && s_ready;
    wire last   = (round == 4'd10);

    always @(posedge clk) begin
        if (rst) begin
            busy <= 1'b0; have_key <= 1'b0; m_valid <= 1'b0;
        end else begin
            if (key_valid && key_ready) have_key <= 1'b1;
            if (m_valid && m_ready)     m_valid  <= 1'b0;
            if (accept)                 busy     <= 1'b1;
            if (busy && last) begin
                busy    <= 1'b0;
                m_valid <= 1'b1;
            end
        end
        // data registers need no reset
        if (key_valid && key_ready) key_r <= key;
        if (accept) begin
            state <= s_data ^ key_r;
            rk    <= key_r;
            rcon  <= 8'h01;
            round <= 4'd1;
        end else if (busy) begin
            state <= (last ? shifted : mixed) ^ rk_next;
            rk    <= rk_next;
            rcon  <= xt(rcon);
            round <= round + 4'd1;
            if (last) m_data <= shifted ^ rk_next;
        end
    end
endmodule
