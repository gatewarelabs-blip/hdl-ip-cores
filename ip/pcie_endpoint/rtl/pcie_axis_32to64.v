// -----------------------------------------------------------------------------
// 32-bit to 64-bit TLP stream adapter. The first DW of a pair goes to [31:0].
// m_tkeep is 8'hFF, or 8'h0F on a last beat that carries one DW.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module pcie_axis_32to64 #(
    parameter TARGET = "FPGA"
) (
    input  wire        clk,
    input  wire        rstn,
    input  wire [31:0] s_tdata,
    input  wire        s_tvalid,
    input  wire        s_tlast,
    output wire        s_tready,
    output wire [63:0] m_tdata,
    output wire [7:0]  m_tkeep,
    output wire        m_tvalid,
    output wire        m_tlast,
    input  wire        m_tready
);
    reg        have_lo;
    reg [31:0] lo;
    wire       emit = have_lo || s_tlast;
    assign m_tdata  = have_lo ? {s_tdata, lo} : {32'd0, s_tdata};
    assign m_tkeep  = have_lo ? 8'hFF : 8'h0F;
    assign m_tvalid = s_tvalid && emit;
    assign m_tlast  = s_tlast;
    assign s_tready = emit ? m_tready : 1'b1;
    always @(posedge clk) begin
        if (!rstn) begin have_lo <= 1'b0; lo <= 32'd0; end
        else if (s_tvalid && s_tready) begin
            have_lo <= !emit;
            if (!emit) lo <= s_tdata;
        end
    end
endmodule
