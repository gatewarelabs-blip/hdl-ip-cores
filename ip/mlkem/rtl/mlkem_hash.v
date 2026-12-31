// -----------------------------------------------------------------------------
// mlkem_hash : one Keccak sponge for the four FIPS 202 functions ML-KEM needs,
//              selected at run time. Uses keccak_round from the sha3 core
//              (one round per clock).
//
//  * mode: 0 SHA3-256, 1 SHA3-512, 2 SHAKE128, 3 SHAKE256. Hold it while busy.
//  * Input stream as in the sha3 core: 64-bit words, in_last with in_bytes = 0..8.
//  * Output: 64-bit words for as long as the user takes them; pulse clear when done.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module mlkem_hash (
    input  wire        clk,
    input  wire        rst,
    input  wire        clear,
    input  wire [1:0]  mode,
    input  wire        in_valid,
    output wire        in_ready,
    input  wire [63:0] in_data,
    input  wire        in_last,
    input  wire [3:0]  in_bytes,
    output wire        out_valid,
    input  wire        out_ready,
    output wire [63:0] out_data
);
    wire [4:0] rate   = (mode == 2'd0) ? 5'd17 : (mode == 2'd1) ? 5'd9 : (mode == 2'd2) ? 5'd21 : 5'd17;
    wire [7:0] suffix = mode[1] ? 8'h1F : 8'h06;

    localparam [1:0] ABSORB = 0, PERM = 1, PAD = 2, SQUEEZE = 3;
    reg [1:0]    st;
    reg [1599:0] s;
    reg [4:0]    idx;
    reg [4:0]    ri;
    reg          final_blk, pad_due;

    wire [1599:0] rnd;
    keccak_round u_round (.a(s), .ri(ri), .y(rnd));

    assign in_ready = (st == ABSORB) && !rst && !clear;
    wire take = in_valid && in_ready;
    wire tail = take && in_last;
    wire full = (in_bytes == 4'd8);

    reg [63:0] word;
    integer k;
    always @* begin
        for (k = 0; k < 8; k = k + 1)
            word[8*k +: 8] = (!in_last || k < in_bytes) ? in_data[8*k +: 8] :
                             (k == in_bytes) ? suffix : 8'h00;
    end
    wire pad_next  = tail && full && (idx != rate - 5'd1);
    wire pad_later = tail && full && (idx == rate - 5'd1);
    wire close     = (tail && !pad_later) || (st == PAD);

    reg [63:0] add [0:24];
    integer i;
    always @* begin
        for (i = 0; i < 25; i = i + 1) begin
            add[i] = 64'h0;
            if (take && idx == i) add[i] = word;
            if (pad_next && idx + 1 == i) add[i] = {56'h0, suffix};
            if (st == PAD && i == 0) add[i] = {56'h0, suffix};
            if (close && i == rate - 5'd1) add[i] = add[i] ^ 64'h8000000000000000;
        end
    end

    assign out_valid = (st == SQUEEZE) && !clear;
    assign out_data  = s[64*idx +: 64];
    wire sent = out_valid && out_ready;

    integer j;
    always @(posedge clk) begin
        for (j = 0; j < 25; j = j + 1) begin
            if (rst || clear)    s[64*j +: 64] <= 64'h0;
            else if (st == PERM) s[64*j +: 64] <= rnd[64*j +: 64];
            else                 s[64*j +: 64] <= s[64*j +: 64] ^ add[j];
        end
        if (rst || clear) begin
            st <= ABSORB; idx <= 0; ri <= 0; final_blk <= 1'b0; pad_due <= 1'b0;
        end else begin
            case (st)
            ABSORB: if (take) begin
                if (in_last) begin
                    idx <= 0; ri <= 0; st <= PERM;
                    if (pad_later) pad_due <= 1'b1;
                    else final_blk <= 1'b1;
                end else if (idx == rate - 5'd1) begin
                    idx <= 0; ri <= 0; st <= PERM;
                end else idx <= idx + 1'b1;
            end
            PERM: begin
                ri <= ri + 1'b1;
                if (ri == 5'd23) begin
                    ri <= 0;
                    if (pad_due) st <= PAD;
                    else if (final_blk) st <= SQUEEZE;
                    else st <= ABSORB;
                end
            end
            PAD: begin pad_due <= 1'b0; final_blk <= 1'b1; st <= PERM; end
            SQUEEZE: if (sent) begin
                if (idx == rate - 5'd1) begin idx <= 0; st <= PERM; end
                else idx <= idx + 1'b1;
            end
            endcase
        end
    end
endmodule
