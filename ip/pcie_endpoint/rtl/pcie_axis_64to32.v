// -----------------------------------------------------------------------------
// 64-bit to 32-bit TLP stream adapter. The first DW of a pair is in [31:0].
// s_tkeep is 8'hFF, or 8'h0F on a last beat that carries one DW.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module pcie_axis_64to32 #(
    parameter TARGET = "FPGA"
) (
    input  wire        clk,
    input  wire        rstn,
    input  wire [63:0] s_tdata,
    input  wire [7:0]  s_tkeep,
    input  wire        s_tvalid,
    input  wire        s_tlast,
    output wire        s_tready,
    output wire [31:0] m_tdata,
    output wire        m_tvalid,
    output wire        m_tlast,
    input  wire        m_tready
);
    reg  hi;                                      // presenting the upper DW
    wire two = s_tkeep[4];
    assign m_tdata  = hi ? s_tdata[63:32] : s_tdata[31:0];
    assign m_tvalid = s_tvalid;
    assign m_tlast  = s_tlast && (hi || !two);
    assign s_tready = m_tready && (hi || !two);
    always @(posedge clk) begin
        if (!rstn) hi <= 1'b0;
        else if (s_tvalid && m_tready) hi <= !hi && two;
    end
endmodule
