// -----------------------------------------------------------------------------
// sha3 : SHA-3 / SHAKE hash core (FIPS 202), one Keccak round per clock.
//
//  * ALG selects the function at build time: "SHA3-224", "SHA3-256", "SHA3-384",
//    "SHA3-512", "SHAKE128" or "SHAKE256". OUT_BYTES sets the SHAKE output length.
//  * Input: 64-bit words, first message byte in bits [7:0]. Every word is full
//    except the last one (in_last = 1), which carries in_bytes = 0..8 bytes
//    (0 allows an empty message).
//  * Output: 64-bit words with out_bytes valid bytes; out_last on the final word.
//  * Absorbing a block takes one clock per word plus 24 clocks of permutation.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module sha3 #(
    parameter TARGET    = "FPGA",        // "FPGA" or "ASIC" (same logic, no memories)
    parameter [63:0] ALG = "SHA3-256",
    parameter OUT_BYTES = 32             // SHAKE only, 1 or more
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        in_valid,
    output wire        in_ready,
    input  wire [63:0] in_data,
    input  wire        in_last,
    input  wire [3:0]  in_bytes,
    output wire        out_valid,
    input  wire        out_ready,
    output wire [63:0] out_data,
    output wire [3:0]  out_bytes,
    output wire        out_last
);
    localparam XOF = (ALG == "SHAKE128") || (ALG == "SHAKE256");
    localparam integer RATE = (ALG == "SHA3-224") ? 18 : (ALG == "SHA3-384") ? 13 : (ALG == "SHA3-512") ? 9 :
                              (ALG == "SHAKE128") ? 21 : 17;                      // rate in 64-bit words
    localparam integer DLEN = XOF ? OUT_BYTES :
                              (ALG == "SHA3-224") ? 28 : (ALG == "SHA3-384") ? 48 : (ALG == "SHA3-512") ? 64 : 32;
    localparam [7:0] SUFFIX = XOF ? 8'h1F : 8'h06;

    localparam [1:0] ABSORB = 0, PERM = 1, PAD = 2, SQUEEZE = 3;
    reg [1:0]    st;
    reg [1599:0] s;
    reg [4:0]    idx;                    // lane being written or read
    reg [4:0]    ri;                     // round
    reg          final_blk, pad_due;
    reg [31:0]   left;                   // output bytes still to send

    wire [1599:0] rnd;
    keccak_round u_round (.a(s), .ri(ri), .y(rnd));

    assign in_ready = (st == ABSORB) && !rst;
    wire take = in_valid && in_ready;
    wire tail = take && in_last;
    wire full = (in_bytes == 4'd8);

    // the message word, limited to its valid bytes, plus the padding byte if it fits
    reg [63:0] word;
    integer k;
    always @* begin
        for (k = 0; k < 8; k = k + 1)
            word[8*k +: 8] = (!in_last || k < in_bytes) ? in_data[8*k +: 8] :
                             (k == in_bytes) ? SUFFIX : 8'h00;
    end
    wire pad_next  = tail && full && (idx != RATE - 1);     // padding starts in the next lane
    wire pad_later = tail && full && (idx == RATE - 1);     // padding needs one more block
    wire close     = (tail && !pad_later) || (st == PAD);   // set the final 0x80

    reg [63:0] add [0:24];
    integer i;
    always @* begin
        for (i = 0; i < 25; i = i + 1) begin
            add[i] = 64'h0;
            if (take && idx == i) add[i] = word;
            if (pad_next && idx + 1 == i) add[i] = {56'h0, SUFFIX};
            if (st == PAD && i == 0) add[i] = {56'h0, SUFFIX};
            if (close && i == RATE - 1) add[i] = add[i] ^ 64'h8000000000000000;
        end
    end

    wire [31:0] now = (left > 8) ? 32'd8 : left;
    assign out_valid = (st == SQUEEZE);
    assign out_data  = s[64*idx +: 64];
    assign out_bytes = now[3:0];
    assign out_last  = (left <= 8);
    wire sent = out_valid && out_ready;

    integer j;
    always @(posedge clk) begin
        for (j = 0; j < 25; j = j + 1) begin
            if (rst || (sent && out_last)) s[64*j +: 64] <= 64'h0;
            else if (st == PERM)           s[64*j +: 64] <= rnd[64*j +: 64];
            else                           s[64*j +: 64] <= s[64*j +: 64] ^ add[j];
        end
        if (rst) begin
            st <= ABSORB; idx <= 0; ri <= 0; final_blk <= 1'b0; pad_due <= 1'b0; left <= 0;
        end else begin
            case (st)
            ABSORB: if (take) begin
                if (in_last) begin
                    idx <= 0; ri <= 0; st <= PERM;
                    if (pad_later) pad_due <= 1'b1;
                    else final_blk <= 1'b1;
                end else if (idx == RATE - 1) begin
                    idx <= 0; ri <= 0; st <= PERM;
                end else idx <= idx + 1'b1;
            end
            PERM: begin
                ri <= ri + 1'b1;
                if (ri == 5'd23) begin
                    ri <= 0;
                    if (pad_due) st <= PAD;
                    else if (final_blk) begin
                        st <= SQUEEZE;
                        if (left == 0) left <= DLEN;
                    end else st <= ABSORB;
                end
            end
            PAD: begin pad_due <= 1'b0; final_blk <= 1'b1; st <= PERM; end
            SQUEEZE: if (sent) begin
                if (out_last) begin st <= ABSORB; idx <= 0; final_blk <= 1'b0; left <= 0; end
                else begin
                    left <= left - 32'd8;
                    if (idx == RATE - 1) begin idx <= 0; st <= PERM; end      // next SHAKE block
                    else idx <= idx + 1'b1;
                end
            end
            endcase
        end
    end
endmodule
