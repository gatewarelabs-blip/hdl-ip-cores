// -----------------------------------------------------------------------------
// udp_ip_tx : builds ARP, ICMP echo reply and UDP/IPv4 frames for the MAC, and
//  keeps a one-entry ARP cache. Frames are sent without preamble, padding or
//  FCS (the MAC adds them). UDP checksum is sent as 0 ("not used", legal for
//  IPv4). UDP payload passes straight through: once a frame has started the
//  application must keep s_udp_tvalid high until s_udp_tlast.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module udp_ip_tx #(
    parameter TARGET = "FPGA",
    parameter PING_AW = 11,
    parameter ARP_TIMEOUT = 125000000,  // clocks per ARP try (1 s at 125 MHz)
    parameter ARP_TRIES = 3,
    parameter ARP_STRICT = 1            // 1 = learn only from replies we asked for
) (
    input  wire               clk,
    input  wire               rst,
    input  wire [47:0]        local_mac,
    input  wire [31:0]        local_ip,

    input  wire [7:0]         s_udp_tdata,
    input  wire               s_udp_tvalid,
    output wire               s_udp_tready,
    input  wire               s_udp_tlast,
    input  wire [31:0]        s_udp_dst_ip,
    input  wire [15:0]        s_udp_src_port,
    input  wire [15:0]        s_udp_dst_port,
    input  wire [15:0]        s_udp_len,        // payload bytes, 1..1472
    output reg                udp_tx_drop,      // pulse: datagram discarded

    output wire [7:0]         tx_tdata,
    output wire               tx_tvalid,
    input  wire               tx_tready,
    output wire               tx_tlast,
    output wire               tx_tuser,

    input  wire               arp_valid,
    input  wire               arp_is_req,
    input  wire [47:0]        arp_sha,
    input  wire [31:0]        arp_spa,

    output reg                arp_rejected,     // pulse: an ARP claim was refused

    input  wire               ping_valid,
    output reg                ping_done,
    input  wire [47:0]        ping_mac,
    input  wire [31:0]        ping_ip,
    input  wire [15:0]        ping_len,
    output wire [PING_AW-1:0] ping_raddr,
    input  wire [7:0]         ping_rdata
);
    localparam S_IDLE = 2'd0, S_HDR = 2'd1, S_PAY = 2'd2, S_DRAIN = 2'd3;
    localparam K_ARP_REPLY = 2'd0, K_ARP_REQ = 2'd1, K_PING = 2'd2, K_UDP = 2'd3;

    reg [1:0]  state, kind;
    reg [15:0] n;                       // byte number in the frame
    reg        early;                   // application ended the datagram too soon

    // one-entry ARP cache
    reg        c_valid;
    reg [31:0] c_ip;
    reg [47:0] c_mac;
    reg        rep_pend;
    reg [47:0] rep_mac;
    reg [31:0] rep_ip;
    reg [31:0] timer;
    reg [3:0]  tries;
    reg        resolving;
    reg [31:0] req_ip;                  // address of the outstanding request
    wire       known = c_valid && c_ip == arp_spa;

    // fields of the frame being sent
    reg [47:0] f_mac;
    reg [31:0] f_ip;
    reg [15:0] f_len, f_sport, f_dport, f_tot, ident;
    reg [19:0] csum_acc;
    wire [16:0] csum_f1 = csum_acc[15:0] + csum_acc[19:16];
    wire [15:0] csum = ~(csum_f1[15:0] + csum_f1[16]);

    wire       bcast  = s_udp_dst_ip == 32'hFFFFFFFF;
    wire       hit    = bcast || (c_valid && c_ip == s_udp_dst_ip);
    wire       len_ok = s_udp_len != 0 && s_udp_len <= 16'd1472;

    // ICMP checksum: type changes from 8 to 0, so add 0x0800 (one's complement)
    reg [15:0] icsum_in;
    wire [16:0] ic1 = {1'b0, icsum_in} + 17'h00800;
    wire [15:0] icsum = ic1[15:0] + ic1[16];

    wire is_arp = kind == K_ARP_REPLY || kind == K_ARP_REQ;
    wire [15:0] hdr_len = is_arp ? 16'd42 : (kind == K_PING) ? 16'd34 : 16'd42;
    wire [15:0] frame_len = is_arp ? 16'd42 : (kind == K_PING) ? 16'd34 + f_len : 16'd42 + f_len;

    // ------------------------------------------------ header bytes
    wire [47:0] eth_dst = (kind == K_ARP_REQ) ? 48'hFFFFFFFFFFFF : f_mac;
    wire [47:0] arp_tha = (kind == K_ARP_REQ) ? 48'd0 : f_mac;
    wire [335:0] arp_frame = {eth_dst, local_mac, 16'h0806, 16'h0001, 16'h0800, 8'd6, 8'd4,
                              (kind == K_ARP_REQ) ? 16'd1 : 16'd2,
                              local_mac, local_ip, arp_tha, f_ip};
    wire [335:0] ip_frame = {f_mac, local_mac, 16'h0800, 8'h45, 8'h00, f_tot, ident, 16'h4000,
                             8'd64, (kind == K_PING) ? 8'd1 : 8'd17, csum, local_ip, f_ip,
                             f_sport, f_dport, f_len + 16'd8, 16'h0000};
    wire [335:0] hdr = is_arp ? arp_frame : ip_frame;
    wire [5:0]   hidx = n[5:0];
    wire [7:0]   hdr_byte = hdr[335 - 8 * hidx -: 8];

    // ------------------------------------------------ output
    wire [15:0] pidx = n - 16'd34;      // index into the ICMP buffer
    wire [7:0]  ping_byte = (pidx == 0) ? 8'h00 : (pidx == 2) ? icsum[15:8] :
                            (pidx == 3) ? icsum[7:0] : ping_rdata;
    wire take = tx_tvalid && tx_tready;
    wire [15:0] pidx_next = (state == S_PAY) ? pidx + (take ? 16'd1 : 16'd0) : 16'd0;
    // during the header, addresses 2 and 3 (the request checksum) are read first
    assign ping_raddr = (state == S_HDR && n < 16'd4)  ? 2 :
                        (state == S_HDR && n < 16'd8)  ? 3 : pidx_next[PING_AW-1:0];

    assign tx_tvalid = (state == S_HDR) || (state == S_PAY && (kind == K_PING || s_udp_tvalid));
    assign tx_tdata  = (state == S_HDR) ? hdr_byte : (kind == K_PING) ? ping_byte : s_udp_tdata;
    assign tx_tlast  = (n == frame_len - 1'b1) || (state == S_PAY && kind == K_UDP && s_udp_tlast);
    assign tx_tuser  = state == S_PAY && kind == K_UDP && s_udp_tlast && n != frame_len - 1'b1;
    assign s_udp_tready = (state == S_PAY && kind == K_UDP && tx_tready) || (state == S_DRAIN);

    always @(posedge clk) begin
        udp_tx_drop <= 1'b0;
        ping_done   <= 1'b0;
        arp_rejected <= 1'b0;
        if (rst) begin
            state <= S_IDLE; kind <= 0; n <= 0; c_valid <= 0; rep_pend <= 0; resolving <= 0;
            timer <= 0; tries <= 0; ident <= 0; early <= 0;
            f_mac <= 0; f_ip <= 0; f_len <= 0; f_sport <= 0; f_dport <= 0; f_tot <= 0;
            c_ip <= 0; c_mac <= 0; req_ip <= 0; icsum_in <= 0; csum_acc <= 0;
        end else begin
            if (timer != 0) timer <= timer - 1'b1;
            // ARP packets addressed to us
            if (arp_valid) begin
                if (arp_is_req) begin rep_pend <= 1'b1; rep_mac <= arp_sha; rep_ip <= arp_spa; end
                if (ARP_STRICT == 0) begin
                    if (!resolving || arp_spa == s_udp_dst_ip) begin
                        c_valid <= 1'b1; c_ip <= arp_spa; c_mac <= arp_sha;
                    end
                end else if (known) begin
                    // never overwrite: a request with another MAC only forces a new lookup
                    if (c_mac != arp_sha) begin
                        arp_rejected <= 1'b1;
                        if (arp_is_req) c_valid <= 1'b0;
                    end
                end else if (!arp_is_req) begin
                    if (resolving && arp_spa == req_ip) begin
                        c_valid <= 1'b1; c_ip <= arp_spa; c_mac <= arp_sha;
                    end else arp_rejected <= 1'b1;          // nobody asked for this reply
                end
            end
            // fetch the request's ICMP checksum while the reply header is being sent
            if (kind == K_PING && state == S_HDR) begin
                if (take && n == 16'd3) icsum_in[15:8] <= ping_rdata;
                if (take && n == 16'd7) icsum_in[7:0]  <= ping_rdata;
            end
            // IPv4 header checksum, ready long before byte 24 is sent
            csum_acc <= 20'h04500 + f_tot + ident + 20'h04000 + {8'd64, (kind == K_PING) ? 8'd1 : 8'd17} +
                        local_ip[31:16] + local_ip[15:0] + f_ip[31:16] + f_ip[15:0];

            case (state)
                S_IDLE: begin
                    n <= 0; early <= 0;
                    if (rep_pend) begin
                        kind <= K_ARP_REPLY; f_mac <= rep_mac; f_ip <= rep_ip; rep_pend <= 1'b0; state <= S_HDR;
                    end else if (ping_valid && !ping_done) begin
                        kind <= K_PING; f_mac <= ping_mac; f_ip <= ping_ip; f_len <= ping_len;
                        f_tot <= ping_len + 16'd20; ident <= ident + 1'b1; state <= S_HDR;
                    end else if (s_udp_tvalid) begin
                        if (!len_ok) begin
                            state <= S_DRAIN; udp_tx_drop <= 1'b1;
                        end else if (hit) begin
                            kind <= K_UDP; f_mac <= bcast ? 48'hFFFFFFFFFFFF : c_mac; f_ip <= s_udp_dst_ip;
                            f_len <= s_udp_len; f_sport <= s_udp_src_port; f_dport <= s_udp_dst_port;
                            f_tot <= s_udp_len + 16'd28; ident <= ident + 1'b1; state <= S_HDR;
                            resolving <= 1'b0; tries <= 0; timer <= 0;
                        end else if (timer == 0) begin
                            if (resolving && tries == ARP_TRIES) begin
                                state <= S_DRAIN; udp_tx_drop <= 1'b1; resolving <= 1'b0; tries <= 0;
                            end else begin
                                kind <= K_ARP_REQ; f_ip <= s_udp_dst_ip; state <= S_HDR;
                                resolving <= 1'b1; req_ip <= s_udp_dst_ip; tries <= tries + 1'b1; timer <= ARP_TIMEOUT;
                            end
                        end
                    end
                end
                S_HDR: if (take) begin
                    n <= n + 1'b1;
                    if (n == hdr_len - 1'b1) begin
                        if (is_arp) state <= S_IDLE;
                        else state <= S_PAY;
                    end
                end
                S_PAY: if (take) begin
                    n <= n + 1'b1;
                    if (tx_tlast) begin
                        if (kind == K_PING) begin state <= S_IDLE; ping_done <= 1'b1; end
                        else state <= s_udp_tlast ? S_IDLE : S_DRAIN;
                    end
                end
                S_DRAIN: if (s_udp_tvalid && s_udp_tlast) state <= S_IDLE;
            endcase
        end
    end
endmodule
