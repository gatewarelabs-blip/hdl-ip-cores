// -----------------------------------------------------------------------------
// interleaver (BASIC) : row-column block interleaver / deinterleaver with a
//                       compile-time ROWS x COLS geometry, one symbol per clock,
//                       ping-pong buffer, no stalls in steady state.
//
//  Definition: block length L = ROWS*COLS. Write rows, read columns:
//     interleaver   output[j] = input[pi(j)],  pi(j) = row*COLS + col, j = col*ROWS + row
//     deinterleaver output[pi(i)] = input[i]   (exact inverse; DEINT = 1)
//  so a DEINT=1 instance with the same ROWS/COLS undoes a DEINT=0 instance.
//
//  Architecture: two banks of L words; frame n is written into one bank while
//  frame n-1 is read from the other. The address generator is a pair of counters
//  and one adder (no multipliers, no division) and permutes the READ side when
//  interleaving and the WRITE side when deinterleaving. Block latency L + 1
//  clocks, output contiguous. in_ready drops only if both banks are full.
//
//  The ADVANCED version adds run-time block geometry, LTE QPP and arbitrary
//  table-loaded permutations, and a programmable convolutional interleaver.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module interleaver #(
    parameter TARGET = "FPGA",
    parameter DW    = 8,
    parameter ROWS  = 8,
    parameter COLS  = 16,
    parameter DEINT = 0                  // 0 = interleave, 1 = deinterleave
) (
    input  wire                     clk,
    input  wire                     rst,

    output wire                     idle,

    input  wire                     in_valid,
    input  wire [DW-1:0]            in_data,
    output wire                     in_ready,

    output reg                      out_valid,
    output reg  [DW-1:0]            out_data,
    output reg                      out_first,
    output reg                      out_last
);
    localparam L  = ROWS * COLS;
    localparam AW = (L > 2) ? $clog2(L) : 1;

    // ---------------- control state ----------------
    reg          wb, rb;
    reg [1:0]    full;
    reg [AW:0]   wcnt, rcnt;
    reg          rd_active;

    wire         wr_fire = in_valid & in_ready;
    wire         wr_last = wr_fire & (wcnt == L - 1);
    wire         rd_last = rd_active & (rcnt == L - 1);

    assign in_ready = ~full[wb] | (rd_last & (rb == wb));
    assign idle     = ~(|full) & ~rd_active & (wcnt == 0);

    // ---------------- address generator (row-column) ----------------
    reg  [AW-1:0] pg_addr;                   // pi(index) of the permuted side
    reg  [AW:0]   pg_row, pg_col;
    wire          pg_step    = DEINT ? wr_fire : rd_active;
    wire          pg_restart = (idle & ~pg_step) | (DEINT ? wr_last : rd_last) | rst;

    always @(posedge clk) begin
        if (pg_restart) begin
            pg_row <= 0; pg_col <= 0; pg_addr <= 0;
        end else if (pg_step) begin
            if (pg_row == ROWS - 1) begin
                pg_row <= 0; pg_col <= pg_col + 1'b1; pg_addr <= pg_col + 1'b1;
            end else begin
                pg_row <= pg_row + 1'b1; pg_addr <= pg_addr + COLS;
            end
        end
    end

    // ---------------- memory ----------------
    reg [DW-1:0] mem [0:(2<<AW)-1];
    wire [AW-1:0] waddr = DEINT ? pg_addr : wcnt[AW-1:0];
    wire [AW-1:0] raddr = DEINT ? rcnt[AW-1:0] : pg_addr;

    always @(posedge clk) begin
        if (wr_fire) mem[{wb, waddr}] <= in_data;
        out_data <= mem[{rb, raddr}];
    end

    always @(posedge clk) begin
        if (rst) begin
            wb <= 0; rb <= 0; full <= 2'b00; wcnt <= 0; rcnt <= 0; rd_active <= 1'b0;
            out_valid <= 1'b0; out_first <= 1'b0; out_last <= 1'b0;
        end else begin
            // write side
            if (wr_fire) begin
                if (wcnt == L - 1) begin
                    wcnt <= 0; wb <= ~wb; full[wb] <= 1'b1;
                end else wcnt <= wcnt + 1'b1;
            end
            // read side
            out_valid <= rd_active;
            out_first <= rd_active & (rcnt == 0);
            out_last  <= rd_last;
            if (rd_active) begin
                if (rd_last) begin
                    full[rb] <= 1'b0; rb <= ~rb; rcnt <= 0;
                    rd_active <= full[~rb] | (wr_last & (wb == ~rb));
                end else rcnt <= rcnt + 1'b1;
            end else if (full[rb]) begin
                rd_active <= 1'b1; rcnt <= 0;
            end
        end
    end
endmodule
