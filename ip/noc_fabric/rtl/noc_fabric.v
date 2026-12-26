// -----------------------------------------------------------------------------
// noc_fabric (BASIC) : W x H mesh of noc_fabric_router with priority classes.
//
// Node n = y*W + x. Each node has one injection port (s_*) and one ejection port
// (m_*), both with the router's native credit protocol:
//   * inject: keep a credit counter per VC, initially DEPTH; send a flit only with a
//     credit; s_credit[n*NVC+v] pulses once per flit the fabric has taken from VC v.
//   * eject : the fabric starts with DEPTH credits per VC; pulse m_credit[n*NVC+v]
//     once for every flit you have consumed.
// VC v belongs to priority class v / VPC; class NCLS-1 is the highest.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module noc_fabric #(
    parameter TARGET       = "FPGA",
    parameter W            = 4,          // mesh columns (1..16)
    parameter H            = 4,          // mesh rows    (1..16)
    parameter DATAW        = 32,         // payload bits (>= 8)
    parameter NCLS         = 2,          // priority classes
    parameter VPC          = 1,          // virtual channels per class
    parameter DEPTH        = 4,          // flit buffers per port and VC
    parameter STARVE_LIMIT = 64,         // anti-starvation bound in clocks, 0 = off
    localparam NVC = NCLS * VPC,
    localparam VCW = (NVC > 1) ? $clog2(NVC) : 1,
    localparam FW  = DATAW + 2,
    localparam N   = W * H
) (
    input  wire               clk,
    input  wire               rst,        // synchronous, active high
    input  wire [N*FW-1:0]    s_flit,
    input  wire [N-1:0]       s_valid,
    input  wire [N*VCW-1:0]   s_vc,
    output wire [N*NVC-1:0]   s_credit,
    output wire [N*FW-1:0]    m_flit,
    output wire [N-1:0]       m_valid,
    output wire [N*VCW-1:0]   m_vc,
    input  wire [N*NVC-1:0]   m_credit,
    output wire [N-1:0]       overflow    // sticky: a sender broke the credit protocol
);
    wire [N*5*FW-1:0]  o_flit, i_flit;
    wire [N*5-1:0]     o_valid, i_valid;
    wire [N*5*VCW-1:0] o_vc, i_vc;
    wire [N*5*NVC-1:0] c_in, c_out;
    wire [N*5-1:0]     ovf;

    genvar n, p;
    generate
        for (n = 0; n < N; n = n + 1) begin : g_r
            localparam X = n % W;
            localparam Y = n / W;
            noc_fabric_router #(.TARGET(TARGET), .X_ID(X), .Y_ID(Y), .CW(4), .DATAW(DATAW), .NCLS(NCLS), .VPC(VPC),
                                .DEPTH(DEPTH), .STARVE_LIMIT(STARVE_LIMIT)) r (
                .clk(clk), .rst(rst),
                .in_flit(i_flit[n*5*FW +: 5*FW]), .in_valid(i_valid[n*5 +: 5]), .in_vc(i_vc[n*5*VCW +: 5*VCW]),
                .in_credit(c_in[n*5*NVC +: 5*NVC]),
                .out_flit(o_flit[n*5*FW +: 5*FW]), .out_valid(o_valid[n*5 +: 5]), .out_vc(o_vc[n*5*VCW +: 5*VCW]),
                .out_credit(c_out[n*5*NVC +: 5*NVC]), .overflow(ovf[n*5 +: 5]));

            // local port
            assign i_flit [(n*5)*FW +: FW]    = s_flit[n*FW +: FW];
            assign i_valid[n*5]               = s_valid[n];
            assign i_vc   [(n*5)*VCW +: VCW]  = s_vc[n*VCW +: VCW];
            assign s_credit[n*NVC +: NVC]     = c_in[(n*5)*NVC +: NVC];
            assign m_flit[n*FW +: FW]         = o_flit[(n*5)*FW +: FW];
            assign m_valid[n]                 = o_valid[n*5];
            assign m_vc[n*VCW +: VCW]         = o_vc[(n*5)*VCW +: VCW];
            assign c_out  [(n*5)*NVC +: NVC]  = m_credit[n*NVC +: NVC];
            assign overflow[n]                = |ovf[n*5 +: 5];

            // mesh links: N(1) <-> S(3) of the router above, E(2) <-> W(4) of the router to the right
            for (p = 1; p <= 4; p = p + 1) begin : g_p
                localparam OPP = (p == 1) ? 3 : (p == 3) ? 1 : (p == 2) ? 4 : 2;
                localparam HAS = (p == 1) ? (Y < H - 1) : (p == 3) ? (Y > 0) : (p == 2) ? (X < W - 1) : (X > 0);
                localparam NB  = !HAS ? n : (p == 1) ? n + W : (p == 3) ? n - W : (p == 2) ? n + 1 : n - 1;
                if (HAS) begin : nb
                    assign i_flit [(n*5+p)*FW +: FW]    = o_flit[(NB*5+OPP)*FW +: FW];
                    assign i_valid[n*5+p]               = o_valid[NB*5+OPP];
                    assign i_vc   [(n*5+p)*VCW +: VCW]  = o_vc[(NB*5+OPP)*VCW +: VCW];
                    assign c_out  [(n*5+p)*NVC +: NVC]  = c_in[(NB*5+OPP)*NVC +: NVC];
                end else begin : edge_port
                    assign i_flit [(n*5+p)*FW +: FW]    = {FW{1'b0}};
                    assign i_valid[n*5+p]               = 1'b0;
                    assign i_vc   [(n*5+p)*VCW +: VCW]  = {VCW{1'b0}};
                    assign c_out  [(n*5+p)*NVC +: NVC]  = {NVC{1'b0}};
                end
            end
        end
    endgenerate
endmodule
