// -----------------------------------------------------------------------------
// aes_decrypt : AES-128 block decryption (FIPS 197 inverse cipher), iterative, one round
//               per clock.
//
//  * Load a key with key_valid (accepted when key_ready). The 11 round keys are expanded
//    into a small register file (11 clocks); blocks are accepted afterwards.
//  * A block is accepted when s_valid & s_ready; the result appears 10 clocks later on
//    m_data with m_valid, and is held until m_ready.
//  * Byte order as in FIPS 197: data[127:120] is the first byte.
//  * Throughput: one block per 11 clocks.
//  * Not hardened against side-channel attacks.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module aes_decrypt #(
    parameter TARGET = "FPGA"            // "FPGA" (round keys map to distributed RAM) or "ASIC" (flip-flops)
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
    reg [127:0] rkmem [0:15];
    reg [127:0] rk, rk_q, state;
    reg [3:0]   round, waddr;
    reg [7:0]   rcon;
    reg         busy, expanding, have_key;

    assign key_ready = !busy && !expanding;
    assign s_ready   = !busy && !expanding && have_key && !key_valid && (!m_valid || m_ready);

    function [7:0] xt;
        input [7:0] a;
        xt = {a[6:0], 1'b0} ^ (a[7] ? 8'h1b : 8'h00);
    endfunction

    // InvMixColumns: multiply by {0e,0b,0d,09}
    function [31:0] invmix;
        input [31:0] c;
        reg [7:0] a [0:3];
        reg [7:0] x2 [0:3], x4 [0:3], x8 [0:3];
        reg [7:0] r [0:3];
        integer k;
        begin
            {a[0], a[1], a[2], a[3]} = c;
            for (k = 0; k < 4; k = k + 1) begin
                x2[k] = xt(a[k]); x4[k] = xt(x2[k]); x8[k] = xt(x4[k]);
            end
            for (k = 0; k < 4; k = k + 1)
                r[k] = (x8[k] ^ x4[k] ^ x2[k]) ^                             // 0e
                       (x8[(k+1)%4] ^ x2[(k+1)%4] ^ a[(k+1)%4]) ^            // 0b
                       (x8[(k+2)%4] ^ x4[(k+2)%4] ^ a[(k+2)%4]) ^            // 0d
                       (x8[(k+3)%4] ^ a[(k+3)%4]);                            // 09
            invmix = {r[0], r[1], r[2], r[3]};
        end
    endfunction

    // ---- data path: InvShiftRows, InvSubBytes, AddRoundKey, InvMixColumns ----
    wire [127:0] shifted, sub, added, mixed;
    genvar i;
    generate
        for (i = 0; i < 16; i = i + 1) begin : g_sr
            assign shifted[127 - 8*i -: 8] = state[127 - 8*((i + 16 - 4*(i % 4)) % 16) -: 8];
        end
        for (i = 0; i < 16; i = i + 1) begin : g_sb
            aes_inv_sbox u (.a(shifted[127 - 8*i -: 8]), .y(sub[127 - 8*i -: 8]));
        end
        for (i = 0; i < 4; i = i + 1) begin : g_mc
            assign mixed[127 - 32*i -: 32] = invmix(added[127 - 32*i -: 32]);
        end
    endgenerate
    assign added = sub ^ rk_q;

    // ---- forward key schedule (run once per key) ----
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

    wire load   = key_valid && key_ready;
    wire accept = s_valid && s_ready;
    wire last   = (round == 4'd0);

    // round-key file: the read address runs one clock ahead of the round that uses it
    wire [3:0] raddr = busy ? round - 4'd1 : 4'd10;
    always @(posedge clk) begin
        if (expanding) rkmem[waddr] <= rk;
        rk_q <= accept ? rkmem[4'd9] : rkmem[raddr];
    end

    always @(posedge clk) begin
        if (rst) begin
            busy <= 1'b0; expanding <= 1'b0; have_key <= 1'b0; m_valid <= 1'b0;
        end else begin
            if (load) begin expanding <= 1'b1; have_key <= 1'b0; end
            if (expanding && waddr == 4'd10) begin expanding <= 1'b0; have_key <= 1'b1; end
            if (m_valid && m_ready) m_valid <= 1'b0;
            if (accept) busy <= 1'b1;
            if (busy && last) begin
                busy    <= 1'b0;
                m_valid <= 1'b1;
            end
        end
        if (load) begin
            rk <= key; waddr <= 4'd0; rcon <= 8'h01;
        end else if (expanding) begin
            rk <= rk_next; waddr <= waddr + 4'd1; rcon <= xt(rcon);
        end
    end

    // last round key, kept in a register for the initial AddRoundKey
    reg [127:0] rk_last;
    always @(posedge clk) if (expanding && waddr == 4'd10) rk_last <= rk;

    always @(posedge clk) begin
        if (accept) begin
            state <= s_data ^ rk_last;
            round <= 4'd9;
        end else if (busy) begin
            state <= mixed;
            round <= round - 4'd1;
            if (last) m_data <= added;
        end
    end
endmodule
