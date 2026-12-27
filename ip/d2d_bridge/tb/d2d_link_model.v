// Link model (testbench only): flight delay, bit errors, lost words, stuck lanes and a cut cable.
`timescale 1ns/1ps
module d2d_link_model #(
    parameter W  = 16,
    parameter FW = 1
) (
    input  wire          tx_clk,
    input  wire [W-1:0]  tx_data,
    input  wire [FW-1:0] tx_frame,
    output reg           rx_clk,
    output reg  [W-1:0]  rx_data,
    output reg  [FW-1:0] rx_frame
);
    real    delay_ns   = 1.7;
    integer flip_ppm   = 0;        // chance per word of flipping one random data bit
    integer drop_ppm   = 0;        // chance per word of losing the frame flag
    integer ctl_ppm    = 0;        // chance per word of flipping a frame flag
    reg [W-1:0] stuck0 = 0, stuck1 = 0;
    reg     cut = 0;               // no clock, no data
    integer n_flip = 0, n_drop = 0;
    integer seed = 1, s0;
    initial if ($value$plusargs("seed=%d", s0)) seed = s0;

    reg [W-1:0]  d;
    reg [FW-1:0] f;
    initial begin rx_clk = 0; rx_data = 0; rx_frame = 0; end

    always @(tx_clk) rx_clk <= #(delay_ns) (cut ? 1'b0 : tx_clk);

    // data changes with the transmit clock edge; corrupt it once per word
    always @(negedge tx_clk) begin
        d = tx_data; f = tx_frame;
        if (({$random(seed)} % 1000000) < flip_ppm) begin d[{$random(seed)} % W] = ~d[{$random(seed)} % W]; n_flip = n_flip + 1; end
        if (({$random(seed)} % 1000000) < drop_ppm && f != 0) begin f = 0; n_drop = n_drop + 1; end
        if (({$random(seed)} % 1000000) < ctl_ppm) f[0] = ~f[0];
        d = (d & ~stuck0) | stuck1;
        if (cut) begin d = 0; f = 0; end
        rx_data  <= #(delay_ns) d;
        rx_frame <= #(delay_ns) f;
    end
endmodule
