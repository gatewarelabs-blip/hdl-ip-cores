// -----------------------------------------------------------------------------
// ldpc_encoder : systematic encoder for the (432, 216) QC-LDPC code of ldpc_code.v.
//
//  * Send 216 information bits (one per clock, in_valid & in_ready). The core then
//    solves the parity bits (about 2100 clocks) and streams the 432-bit codeword out:
//    information first, then parity; out_last on the final bit.
//  * Back-pressure: a bit is taken when out_valid and out_ready are both high; the output
//    holds otherwise. Tie out_ready to 1 if the receiver is always ready.
//  * Parity is solved in two passes. Pass 1: adding all four layers cancels every
//    parity column except column 4, so p4 = XOR of all information circulants.
//    Pass 2: layers 0, 1, 2 then give columns 5, 6, 7, one bit per check.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module ldpc_encoder #(
    parameter TARGET = "FPGA"            // "FPGA" (distributed/block RAM) or "ASIC"
) (
    input  wire clk,
    input  wire rst,
    input  wire in_valid,
    input  wire in_data,
    output wire in_ready,
    input  wire out_ready,
    output reg  out_valid,
    output reg  out_data,
    output reg  out_first,
    output reg  out_last
);
    localparam [8:0] K = 216, N = 432;
    localparam [2:0] LOAD = 0, ENC = 1, FLUSH = 2, OUT = 3;
    reg [2:0] st;
    reg       pass2;
    reg [8:0] n;
    reg [4:0] e;                         // circulant
    reg [5:0] i;                         // check inside the layer
    reg [4:0] efirst;
    reg [1:0] layer;

    wire       last, diag;
    wire [2:0] col;
    wire [5:0] shift;
    ldpc_code u_code (.idx(e), .last(last), .diag(diag), .col(col), .shift(shift));

    wire [6:0] pos  = {1'b0, i} + {1'b0, shift};
    wire [5:0] pmod = (pos >= 7'd54) ? pos - 7'd54 : pos[5:0];
    wire [8:0] bit_addr = col * 6'd54 + pmod;

    reg       cb [0:511];
    reg       q;
    wire      adv = !out_valid || out_ready;   // output stage may move
    reg       p_v, p_first, p_use, p_wr;
    reg [8:0] p_dst;
    reg       acc;

    assign in_ready = (st == LOAD) && !rst;
    wire   take = in_valid && in_ready;
    wire   xorv = (p_first ? 1'b0 : acc) ^ (p_use ? q : 1'b0);
    wire   info = (col < 3'd4);           // circulant of an information column

    wire       we    = take || (p_v && p_wr);
    wire [8:0] waddr = take ? n : p_dst;
    wire       wdata = take ? in_data : xorv;
    wire [8:0] raddr = (st == OUT) ? n : bit_addr;
    always @(posedge clk) begin
        if (we) cb[waddr] <= wdata;
        if (st != OUT || adv) q <= cb[raddr];
    end

    reg o1, o1f, o1l;
    always @(posedge clk) begin
        p_v <= 1'b0;
        if (p_v) acc <= xorv;
        if (adv) begin
            o1 <= 1'b0; o1f <= 1'b0; o1l <= 1'b0;
            out_valid <= o1; out_first <= o1f; out_last <= o1l;
            out_data  <= q;
        end
        if (rst) begin
            st <= LOAD; n <= 0; out_valid <= 1'b0; o1 <= 1'b0; pass2 <= 1'b0;
        end else begin
            case (st)
            LOAD: if (take) begin
                if (n == K - 1) begin st <= ENC; n <= 0; e <= 0; efirst <= 0; i <= 0; layer <= 0; pass2 <= 1'b0; end
                else n <= n + 1'b1;
            end
            ENC: begin                   // one circulant per clock
                p_v <= 1'b1;
                if (!pass2) begin        // all circulants for check i of every layer: p4[i]
                    p_first <= (e == 5'd0);
                    p_use   <= info;
                    p_wr    <= (e == 5'd20);
                    p_dst   <= K + i;
                    if (e != 5'd20) e <= e + 1'b1;
                    else st <= FLUSH;
                end else begin           // one layer: the last circulant is the bit being solved
                    p_first <= (e == efirst);
                    p_use   <= !diag;
                    p_wr    <= diag;
                    p_dst   <= bit_addr;
                    if (!last) e <= e + 1'b1;
                    else st <= FLUSH;
                end
            end
            FLUSH: if (!p_v) begin       // parity bit written before anything reads it
                if (!pass2) begin
                    st <= ENC; e <= 0;
                    if (i != 6'd53) i <= i + 1'b1;
                    else begin i <= 0; pass2 <= 1'b1; end
                end else if (i != 6'd53) begin i <= i + 1'b1; e <= efirst; st <= ENC; end
                else if (layer != 2'd2) begin
                    i <= 0; layer <= layer + 1'b1; e <= e + 1'b1; efirst <= e + 1'b1; st <= ENC;
                end else begin st <= OUT; n <= 0; end
            end
            OUT: begin                   // stay here until the last bit has been taken
                if (adv && n != N) begin
                    o1 <= 1'b1; o1f <= (n == 0); o1l <= (n == N - 1);
                    n <= n + 1'b1;
                end else if (n == N && !o1 && !out_valid) begin st <= LOAD; n <= 0; end
            end
            default: st <= LOAD;
            endcase
        end
    end
endmodule
