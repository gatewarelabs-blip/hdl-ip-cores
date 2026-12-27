// Two bridges on unrelated clocks, joined by the link model. Each chip's local master
// reads and writes a memory on the other chip. Checks: no access ever returns wrong data
// with OKAY, every access ends, and without errors every access is OKAY.
`timescale 1ns/1ps
module tb_d2d_bridge;
    localparam LANES = 16;
    real half_a = 1.666, half_b = 2.350;
    reg clk_a = 0, clk_b = 0;
    always #(half_a) clk_a = ~clk_a;
    always #(half_b) clk_b = ~clk_b;
    reg aresetn = 0;

    wire              ab_clk, ba_clk, ab_rclk, ba_rclk;
    wire [LANES-1:0]  ab_d, ba_d, ab_rd, ba_rd;
    wire              ab_f, ba_f, ab_rf, ba_rf;
    d2d_link_model #(.W(LANES), .FW(1)) l_ab (.tx_clk(ab_clk), .tx_data(ab_d), .tx_frame(ab_f),
                                             .rx_clk(ab_rclk), .rx_data(ab_rd), .rx_frame(ab_rf));
    d2d_link_model #(.W(LANES), .FW(1)) l_ba (.tx_clk(ba_clk), .tx_data(ba_d), .tx_frame(ba_f),
                                             .rx_clk(ba_rclk), .rx_data(ba_rd), .rx_frame(ba_rf));

    integer errors = 0;
    integer n_ok [0:1];
    integer n_err[0:1];
    reg run = 0;
    reg expect_clean = 1;
    integer done_a = 0, done_b = 0;

    `define SIDE(N, CLK, TXC, TXD, TXF, RXC, RXD, RXF)                                          \
    reg  [31:0] s_awaddr_``N, s_wdata_``N, s_araddr_``N;                                        \
    reg  [3:0]  s_wstrb_``N;                                                                    \
    reg         s_awvalid_``N = 0, s_wvalid_``N = 0, s_arvalid_``N = 0;                          \
    reg         s_bready_``N = 0, s_rready_``N = 0;                                             \
    wire        s_awready_``N, s_wready_``N, s_arready_``N, s_bvalid_``N, s_rvalid_``N;         \
    wire [1:0]  s_bresp_``N, s_rresp_``N;                                                       \
    wire [31:0] s_rdata_``N;                                                                    \
    wire [31:0] m_awaddr_``N, m_wdata_``N, m_araddr_``N;                                        \
    wire [3:0]  m_wstrb_``N;                                                                    \
    wire        m_awvalid_``N, m_wvalid_``N, m_arvalid_``N, m_bready_``N, m_rready_``N;         \
    reg         m_awready_``N = 0, m_wready_``N = 0, m_arready_``N = 0;                          \
    reg         m_bvalid_``N = 0, m_rvalid_``N = 0;                                             \
    reg  [31:0] m_rdata_``N;                                                                    \
    wire [15:0] crc_``N, to_``N;                                                                \
    d2d_bridge #(.LANES(LANES), .TIMEOUT(256)) u_``N (                                           \
        .clk(CLK), .aresetn(aresetn),                                                           \
        .s_axil_awaddr(s_awaddr_``N), .s_axil_awvalid(s_awvalid_``N), .s_axil_awready(s_awready_``N), \
        .s_axil_wdata(s_wdata_``N), .s_axil_wstrb(s_wstrb_``N), .s_axil_wvalid(s_wvalid_``N),   \
        .s_axil_wready(s_wready_``N), .s_axil_bresp(s_bresp_``N), .s_axil_bvalid(s_bvalid_``N), \
        .s_axil_bready(s_bready_``N), .s_axil_araddr(s_araddr_``N), .s_axil_arvalid(s_arvalid_``N), \
        .s_axil_arready(s_arready_``N), .s_axil_rdata(s_rdata_``N), .s_axil_rresp(s_rresp_``N), \
        .s_axil_rvalid(s_rvalid_``N), .s_axil_rready(s_rready_``N),                             \
        .m_axil_awaddr(m_awaddr_``N), .m_axil_awvalid(m_awvalid_``N), .m_axil_awready(m_awready_``N), \
        .m_axil_wdata(m_wdata_``N), .m_axil_wstrb(m_wstrb_``N), .m_axil_wvalid(m_wvalid_``N),   \
        .m_axil_wready(m_wready_``N), .m_axil_bresp(2'b00), .m_axil_bvalid(m_bvalid_``N),       \
        .m_axil_bready(m_bready_``N), .m_axil_araddr(m_araddr_``N), .m_axil_arvalid(m_arvalid_``N), \
        .m_axil_arready(m_arready_``N), .m_axil_rdata(m_rdata_``N), .m_axil_rresp(2'b00),       \
        .m_axil_rvalid(m_rvalid_``N), .m_axil_rready(m_rready_``N),                             \
        .link_tx_clk(TXC), .link_tx_data(TXD), .link_tx_frame(TXF),                             \
        .rclk(RXC), .link_rx_data(RXD), .link_rx_frame(RXF),                                    \
        .stat_crc_errors(crc_``N), .stat_timeouts(to_``N));                                     \
    /* memory slave that remote accesses land in */                                             \
    reg [31:0] mem_``N [0:63];                                                                  \
    reg [31:0] wa_``N, wd_``N; reg [3:0] ws_``N; reg ha_``N = 0, hw_``N = 0;                    \
    integer k_``N;                                                                              \
    always @(posedge CLK) begin                                                                 \
        m_awready_``N <= $random; m_wready_``N <= $random; m_arready_``N <= $random;            \
        if (m_awvalid_``N && m_awready_``N) begin wa_``N <= m_awaddr_``N; ha_``N <= 1; end       \
        if (m_wvalid_``N && m_wready_``N) begin wd_``N <= m_wdata_``N; ws_``N <= m_wstrb_``N; hw_``N <= 1; end \
        if (ha_``N && hw_``N && !m_bvalid_``N) begin                                            \
            for (k_``N = 0; k_``N < 4; k_``N = k_``N + 1)                                        \
                if (ws_``N[k_``N]) mem_``N[wa_``N[7:2]][8*k_``N +: 8] <= wd_``N[8*k_``N +: 8];  \
            ha_``N <= 0; hw_``N <= 0; m_bvalid_``N <= 1;                                        \
        end                                                                                     \
        if (m_bvalid_``N && m_bready_``N) m_bvalid_``N <= 0;                                    \
        if (m_arvalid_``N && m_arready_``N) begin m_rvalid_``N <= 1; m_rdata_``N <= mem_``N[m_araddr_``N[7:2]]; end \
        if (m_rvalid_``N && m_rready_``N) m_rvalid_``N <= 0;                                    \
    end

    `SIDE(a, clk_a, ab_clk, ab_d, ab_f, ba_rclk, ba_rd, ba_rf)
    `SIDE(b, clk_b, ba_clk, ba_d, ba_f, ab_rclk, ab_rd, ab_rf)

    // Local master: write a fresh word, read it back. The data is unique, so a wrong
    // or stale value with OKAY is detected.
    `define MASTER(N, CLK, IDX)                                                                 \
    task xfer_``N(input integer i);                                                             \
        reg [31:0] addr, data, got; reg [1:0] br, rr; integer guard;                            \
        begin                                                                                   \
            addr = (i % 64) * 4; data = {(IDX == 0) ? 4'hA : 4'hB, i[27:0]} ^ 32'h005A0000;                   \
            @(negedge CLK); s_awaddr_``N = addr; s_wdata_``N = data; s_wstrb_``N = 4'hF;        \
            s_awvalid_``N = 1; s_wvalid_``N = 1;                                                \
            guard = 0; @(posedge CLK); while (!s_awready_``N && guard < 2000) begin @(posedge CLK); guard = guard + 1; end \
            @(negedge CLK); s_awvalid_``N = 0; s_wvalid_``N = 0; s_bready_``N = 1;              \
            guard = 0; @(posedge CLK); while (!s_bvalid_``N && guard < 2000) begin @(posedge CLK); guard = guard + 1; end \
            br = s_bresp_``N; if (guard >= 2000) begin errors = errors + 1; $display("write hang"); end \
            @(negedge CLK); s_bready_``N = 0;                                                   \
            s_araddr_``N = addr; s_arvalid_``N = 1;                                             \
            guard = 0; @(posedge CLK); while (!s_arready_``N && guard < 2000) begin @(posedge CLK); guard = guard + 1; end \
            @(negedge CLK); s_arvalid_``N = 0; s_rready_``N = 1;                                \
            guard = 0; @(posedge CLK); while (!s_rvalid_``N && guard < 2000) begin @(posedge CLK); guard = guard + 1; end \
            rr = s_rresp_``N; got = s_rdata_``N; if (guard >= 2000) begin errors = errors + 1; $display("read hang"); end \
            @(negedge CLK); s_rready_``N = 0;                                                   \
            if (br == 0 && rr == 0) begin                                                       \
                n_ok[IDX] = n_ok[IDX] + 1;                                                      \
                if (got !== data) begin errors = errors + 1; $display("BAD DATA %h %h at %0t", got, data, $time); end \
            end else n_err[IDX] = n_err[IDX] + 1;                                               \
        end                                                                                     \
    endtask

    `MASTER(a, clk_a, 0)
    `MASTER(b, clk_b, 1)

    integer i, j;
    task traffic(input integer n, input integer base);
        begin
            n_ok[0] = 0; n_ok[1] = 0; n_err[0] = 0; n_err[1] = 0;
            fork
                for (i = 0; i < n; i = i + 1) xfer_a(base + i);
                for (j = 0; j < n; j = j + 1) xfer_b(base + j);
            join
            $display("  ok %0d/%0d, SLVERR %0d/%0d, crc errors %0d/%0d, timeouts %0d/%0d",
                     n_ok[0], n_ok[1], n_err[0], n_err[1], crc_a, crc_b, to_a, to_b);
        end
    endtask

    initial begin
        repeat (10) @(posedge clk_b); aresetn = 1; repeat (20) @(posedge clk_b);

        $display("clean link, clocks 1:1.41");
        traffic(200, 0);
        if (n_err[0] + n_err[1] != 0 || crc_a != 0 || crc_b != 0) errors = errors + 1;

        $display("bit errors and lost words");
        l_ab.flip_ppm = 5000; l_ba.flip_ppm = 5000; l_ab.drop_ppm = 3000; l_ba.drop_ppm = 3000;
        l_ab.ctl_ppm = 1000; l_ba.ctl_ppm = 1000;
        traffic(600, 1000);
        if (n_err[0] + n_err[1] == 0 || crc_a == 0 || crc_b == 0 || n_ok[0] < 300 || n_ok[1] < 300) errors = errors + 1;
        l_ab.flip_ppm = 0; l_ba.flip_ppm = 0; l_ab.drop_ppm = 0; l_ba.drop_ppm = 0; l_ab.ctl_ppm = 0; l_ba.ctl_ppm = 0;

        $display("cable cut: every access must still end");
        l_ab.cut = 1; l_ba.cut = 1;
        traffic(10, 3000);
        if (n_ok[0] + n_ok[1] != 0) errors = errors + 1;
        l_ab.cut = 0; l_ba.cut = 0;
        repeat (50) @(posedge clk_b);

        $display("cable back");
        traffic(100, 4000);
        if (n_err[0] + n_err[1] != 0) errors = errors + 1;

        $display("clocks 200 ppm apart");
        half_a = 1.6660; half_b = 1.66633;
        traffic(200, 5000);
        if (n_err[0] + n_err[1] != 0) errors = errors + 1;

        if (errors == 0) $display("TEST PASSED");
        else $display("TEST FAILED (%0d)", errors);
        $finish;
    end
    initial begin #30000000 $display("TIMEOUT TEST FAILED"); $finish; end
endmodule
