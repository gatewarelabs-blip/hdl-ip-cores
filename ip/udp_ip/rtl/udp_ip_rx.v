// -----------------------------------------------------------------------------
// udp_ip_rx : parses Ethernet frames (no preamble, no FCS) from the MAC.
//  ARP, IPv4 header checksum, UDP payload out, ICMP echo request capture.
//  Not supported: IP options, IP fragments, VLAN tags (frames are dropped).
//  The UDP checksum of received datagrams is not checked.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module udp_ip_rx #(
    parameter TARGET = "FPGA",
    parameter PING_AW = 11              // ICMP buffer of 2^PING_AW bytes
) (
    input  wire               clk,
    input  wire               rst,
    input  wire [47:0]        local_mac,
    input  wire [31:0]        local_ip,

    input  wire [7:0]         rx_tdata,
    input  wire               rx_tvalid,
    input  wire               rx_tlast,
    input  wire               rx_tuser,

    output reg  [7:0]         m_udp_tdata,
    output reg                m_udp_tvalid,
    output reg                m_udp_tlast,
    output reg                m_udp_tuser,
    output reg  [31:0]        m_udp_src_ip,
    output reg  [15:0]        m_udp_src_port,
    output reg  [15:0]        m_udp_dst_port,
    output reg  [15:0]        m_udp_len,

    output reg                st_valid,      // one pulse for every received frame
    output reg  [3:0]         st_code,
    output reg                ip_conflict,   // another MAC claims local_ip

    output reg                arp_valid,     // pulse: a good ARP packet for us
    output reg                arp_is_req,
    output reg  [47:0]        arp_sha,
    output reg  [31:0]        arp_spa,

    output reg                ping_valid,    // level: an echo request is stored
    input  wire               ping_done,
    output reg  [47:0]        ping_mac,
    output reg  [31:0]        ping_ip,
    output reg  [15:0]        ping_len,      // ICMP message length
    input  wire [PING_AW-1:0] ping_raddr,
    output wire [7:0]         ping_rdata
);
    reg [15:0] n;                       // byte number in the frame
    reg [47:0] dmac, smac;
    reg [15:0] etype, tot_len, oper;
    reg [7:0]  vihl, proto, icmp_type, icmp_code;
    reg        frag;
    reg [31:0] src_ip, dst_ip, spa, tpa;
    reg [47:0] sha;
    reg [23:0] sum;                     // IPv4 header one's complement sum
    reg [7:0]  hi_byte;
    reg [15:0] udp_len, sport, dport;
    reg [7:0]  hold;
    reg        have_hold, flush, flush_user;
    reg [7:0]  flush_data;

    wire [16:0] sum_f1 = sum[15:0] + sum[23:16];
    wire [15:0] sum_f2 = sum_f1[15:0] + sum_f1[16];

    wire mac_ok = (dmac == local_mac) || (dmac == 48'hFFFFFFFFFFFF);
    wire ip_ok  = mac_ok && etype == 16'h0800 && vihl == 8'h45 && !frag && sum_f2 == 16'hFFFF &&
                  (dst_ip == local_ip || dst_ip == 32'hFFFFFFFF);
    wire is_udp  = ip_ok && proto == 8'd17;
    wire is_icmp = ip_ok && proto == 8'd1 && dst_ip == local_ip && dmac == local_mac;

    wire [16:0] ip_end = {1'b0, tot_len} + 17'd14;          // first byte after the IP packet
    wire udp_pay = is_udp && n >= 16'd42 && {1'b0, n} < {1'b0, udp_len} + 17'd34 && {1'b0, n} < ip_end;
    wire udp_len_ok = udp_len >= 16'd8 && {1'b0, udp_len} + 17'd20 <= {1'b0, tot_len};

    // the datagram did not end before the frame did
    wire short_frame = {1'b0, n} + 17'd1 < {1'b0, udp_len} + 17'd34;

    // ICMP message buffer
    wire icmp_byte = n >= 16'd34 && {1'b0, n} < ip_end && ({1'b0, n} - 17'd34) < (17'd1 << PING_AW);
    reg  cap;                                               // this frame may use the buffer
    wire we = rx_tvalid && (n == 16'd34 ? !ping_valid : cap) && icmp_byte && etype == 16'h0800 && proto == 8'd1;
    wire [15:0] waddr16 = n - 16'd34;
    wire [PING_AW-1:0] waddr = waddr16[PING_AW-1:0];
    generate
        if (TARGET == "FPGA") begin : g_fpga
            (* ram_style = "block" *) reg [7:0] mem [0:(1<<PING_AW)-1];
            reg [7:0] q;
            always @(posedge clk) begin
                if (we) mem[waddr] <= rx_tdata;
                q <= mem[ping_raddr];
            end
            assign ping_rdata = q;
        end else begin : g_asic
            reg [7:0] mem [0:(1<<PING_AW)-1];
            reg [7:0] q;
            always @(posedge clk) begin
                if (we) mem[waddr] <= rx_tdata;
                q <= mem[ping_raddr];
            end
            assign ping_rdata = q;
        end
    endgenerate

    reg        arp_fmt_ok;

    // ------------------------------------------------ one verdict for every frame
    wire [16:0] flen = {1'b0, n} + 17'd1;
    reg  [3:0]  v_now;
    always @* begin
        if (rx_tuser)                       v_now = 4'd3;       // flagged bad by the MAC
        else if (flen < 17'd14)             v_now = 4'd12;      // truncated
        else if (etype == 16'h0806) begin
            if (flen < 17'd42)              v_now = 4'd12;
            else if (!(dmac == local_mac || dmac == 48'hFFFFFFFFFFFF) || tpa != local_ip) v_now = 4'd4;
            else if (!arp_fmt_ok || (oper != 16'd1 && oper != 16'd2) || spa == local_ip) v_now = 4'd8;
            else                            v_now = 4'd1;       // ARP taken
        end else if (etype != 16'h0800)     v_now = 4'd5;       // other EtherType
        else if (flen < 17'd34)             v_now = 4'd12;
        else if (vihl != 8'h45 || tot_len < 16'd20 || sum_f2 != 16'hFFFF) v_now = 4'd6;
        else if (frag)                      v_now = 4'd7;
        else if (!(mac_ok && (dst_ip == local_ip || dst_ip == 32'hFFFFFFFF))) v_now = 4'd4;
        else if (flen < ip_end)             v_now = 4'd12;
        else if (proto == 8'd17) begin
                if (!udp_len_ok || short_frame) v_now = 4'd12;
                else v_now = 4'd0;                            // datagram delivered
        end else if (proto == 8'd1) begin
                if (!(dst_ip == local_ip && dmac == local_mac)) v_now = 4'd4;
                else if (icmp_type != 8'd8 || icmp_code != 8'd0 || tot_len < 16'd28) v_now = 4'd8;
                else if (!cap || ping_valid || ({1'b0, tot_len} - 17'd20) > (17'd1 << PING_AW)) v_now = 4'd11;
                else v_now = 4'd2;                                  // ping will be answered
        end else                            v_now = 4'd8;       // other IP protocol
    end

    always @(posedge clk) begin
        st_valid <= 1'b0; ip_conflict <= 1'b0;
        if (rst) begin st_code <= 0; arp_fmt_ok <= 0; end
        else if (rx_tvalid) begin
            if (n == 16'd14) arp_fmt_ok <= rx_tdata == 8'h00;
            if ((n == 16'd15 && rx_tdata != 8'h01) || (n == 16'd16 && rx_tdata != 8'h08) ||
                (n == 16'd17 && rx_tdata != 8'h00) || (n == 16'd18 && rx_tdata != 8'h06) ||
                (n == 16'd19 && rx_tdata != 8'h04)) arp_fmt_ok <= 1'b0;
            if (rx_tlast) begin
                st_valid <= 1'b1; st_code <= v_now;
                // somebody else is using our IP address
                if (!rx_tuser && etype == 16'h0806 && flen >= 17'd42 && arp_fmt_ok && spa == local_ip &&
                    sha != local_mac) ip_conflict <= 1'b1;
            end
        end
    end

    always @(posedge clk) begin
        m_udp_tvalid <= 1'b0;
        arp_valid    <= 1'b0;
        flush        <= 1'b0;
        if (flush) begin
            m_udp_tvalid <= 1'b1; m_udp_tlast <= 1'b1; m_udp_tdata <= flush_data; m_udp_tuser <= flush_user;
        end
        if (ping_done) ping_valid <= 1'b0;
        if (rst) begin
            n <= 0; sum <= 0; have_hold <= 0; ping_valid <= 0; cap <= 0; flush <= 0;
            m_udp_tlast <= 0; m_udp_tuser <= 0;
        end else if (rx_tvalid) begin
            n <= rx_tlast ? 16'd0 : (n == 16'hFFFF ? n : n + 1'b1);
            if (n == 0) begin sum <= 0; frag <= 0; have_hold <= 0; cap <= 0; end
            if (n == 16'd34)            cap <= !ping_valid;
            if (n < 6)                  dmac <= {dmac[39:0], rx_tdata};
            if (n >= 6 && n < 12)       smac <= {smac[39:0], rx_tdata};
            if (n == 12 || n == 13)     etype <= {etype[7:0], rx_tdata};
            // IPv4
            if (n == 14)                vihl <= rx_tdata;
            if (n == 16 || n == 17)     tot_len <= {tot_len[7:0], rx_tdata};
            if (n == 20)                frag <= rx_tdata[5] || rx_tdata[4:0] != 0;
            if (n == 21 && rx_tdata != 0) frag <= 1'b1;
            if (n == 23)                proto <= rx_tdata;
            if (n >= 26 && n < 30)      src_ip <= {src_ip[23:0], rx_tdata};
            if (n >= 30 && n < 34)      dst_ip <= {dst_ip[23:0], rx_tdata};
            if (n >= 14 && n < 34) begin
                if (!n[0]) hi_byte <= rx_tdata;
                else sum <= sum + {hi_byte, rx_tdata};
            end
            // ARP
            if (n == 20 || n == 21)     oper <= {oper[7:0], rx_tdata};
            if (n >= 22 && n < 28)      sha <= {sha[39:0], rx_tdata};
            if (n >= 28 && n < 32)      spa <= {spa[23:0], rx_tdata};
            if (n >= 38 && n < 42)      tpa <= {tpa[23:0], rx_tdata};
            // ICMP / UDP
            if (n == 34)                icmp_type <= rx_tdata;
            if (n == 35)                icmp_code <= rx_tdata;
            if (n == 34 || n == 35)     sport <= {sport[7:0], rx_tdata};
            if (n == 36 || n == 37)     dport <= {dport[7:0], rx_tdata};
            if (n == 38 || n == 39)     udp_len <= {udp_len[7:0], rx_tdata};
            // the sideband outputs change only when a datagram for us starts
            if (n == 41 && is_udp) begin
                m_udp_src_ip <= src_ip; m_udp_src_port <= sport; m_udp_dst_port <= dport; m_udp_len <= udp_len - 16'd8;
            end

            // UDP payload: one byte is held back so that the last one carries tlast/tuser
            if (udp_pay && udp_len_ok) begin
                hold <= rx_tdata; have_hold <= 1'b1;
                if (have_hold) begin
                    m_udp_tvalid <= 1'b1; m_udp_tdata <= hold; m_udp_tlast <= 1'b0; m_udp_tuser <= 1'b0;
                end
            end

            if (rx_tlast) begin
                have_hold <= 1'b0;
                if (udp_pay && udp_len_ok) begin
                    if (have_hold) begin
                        // the held byte leaves now, the current one in the next clock
                        flush <= 1'b1; flush_data <= rx_tdata; flush_user <= rx_tuser || short_frame;
                    end else begin
                        m_udp_tvalid <= 1'b1; m_udp_tlast <= 1'b1; m_udp_tdata <= rx_tdata;
                        m_udp_tuser <= rx_tuser || short_frame;
                    end
                end else if (have_hold) begin
                    m_udp_tvalid <= 1'b1; m_udp_tlast <= 1'b1; m_udp_tdata <= hold;
                    m_udp_tuser <= rx_tuser || short_frame;
                end
                if (!rx_tuser && mac_ok && etype == 16'h0806 && n >= 16'd41 && tpa == local_ip &&
                    (oper == 16'd1 || oper == 16'd2) && arp_fmt_ok && spa != local_ip) begin
                    arp_valid <= 1'b1; arp_is_req <= (oper == 16'd1); arp_sha <= sha; arp_spa <= spa;
                end
                if (!rx_tuser && cap && !ping_valid && is_icmp && icmp_type == 8'd8 && icmp_code == 8'd0 &&
                    tot_len >= 16'd28 && {1'b0, n} + 17'd1 >= ip_end &&
                    ({1'b0, tot_len} - 17'd20) <= (17'd1 << PING_AW)) begin
                    ping_valid <= 1'b1; ping_mac <= smac; ping_ip <= src_ip; ping_len <= tot_len - 16'd20;
                end
            end
        end
    end
endmodule
