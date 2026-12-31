// -----------------------------------------------------------------------------
// qspi_flash : QSPI NOR flash controller with execute-in-place.
//
//  s_mem_*  AXI4-Lite, the XIP window.  A read returns the little-endian flash
//           word at araddr (bits [1:0] ignored).  Writes answer SLVERR.
//  s_reg_*  AXI4-Lite, control and status; full-word writes only.
//      0x00 CTRL   W  1 program  2 erase 4 KB  3 erase 64 KB  4 erase chip
//                     5 read status  6 write status-2  7 read JEDEC ID
//      0x04 STATUS R  [0] busy [1] done [2] error [3] ready [15:8] SR1 [23:16] SR2
//      0x08 ADDR   RW flash byte address
//      0x0C LEN    RW bytes to program, 1..256, not crossing a 256-byte page
//      0x10 ID     R  JEDEC ID {capacity, type, manufacturer}
//      0x14 WSR    RW value written by op 6
//      0x100-0x1FF    W  page buffer; byte 0 is bits [7:0] of 0x100
//
//  Program and erase run entirely in hardware (write enable, check, command,
//  busy polling).  An XIP read that arrives meanwhile is held until the flash is
//  ready again, so it never returns data from a busy device.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module qspi_flash #(
    parameter        TARGET        = "FPGA",
    parameter        READ_MODE     = "QUAD_IO",   // "SINGLE", "QUAD_OUT" or "QUAD_IO"
    parameter        ADDR_BYTES    = 3,           // 3 or 4 (4 needs the 4-byte opcodes below)
    parameter        CLK_DIV       = 3,           // sck = clk / (2*CLK_DIV)
    parameter        RX_DELAY      = 0,           // extra clk cycles before sampling input
    parameter        PROG_QUAD     = 0,           // 1: quad input page program
    parameter        CS_HIGH       = 16,          // clk cycles cs_n stays high (tSHSL)
    parameter [7:0]  CMD_READ_SINGLE   = 8'h0B,
    parameter [7:0]  CMD_READ_QUAD_OUT = 8'h6B,
    parameter [7:0]  CMD_READ_QUAD_IO  = 8'hEB,
    parameter        DUMMY_SINGLE      = 8,
    parameter        DUMMY_QUAD_OUT    = 8,
    parameter        DUMMY_QUAD_IO     = 4,       // after the mode byte
    parameter [7:0]  CMD_PROGRAM       = 8'h02,
    parameter [7:0]  CMD_PROGRAM_QUAD  = 8'h32,
    parameter [7:0]  CMD_ERASE_SECTOR  = 8'h20,
    parameter [7:0]  CMD_ERASE_BLOCK   = 8'hD8,
    parameter [7:0]  CMD_ERASE_CHIP    = 8'hC7,
    parameter [7:0]  CMD_WRITE_SR2     = 8'h31
) (
    input  wire        clk,
    input  wire        rst,

    input  wire        s_mem_arvalid,
    output wire        s_mem_arready,
    input  wire [31:0] s_mem_araddr,
    output reg         s_mem_rvalid,
    input  wire        s_mem_rready,
    output reg  [31:0] s_mem_rdata,
    output wire [1:0]  s_mem_rresp,
    input  wire        s_mem_awvalid,
    output wire        s_mem_awready,
    input  wire        s_mem_wvalid,
    output wire        s_mem_wready,
    output reg         s_mem_bvalid,
    input  wire        s_mem_bready,
    output wire [1:0]  s_mem_bresp,

    input  wire        s_reg_awvalid,
    output wire        s_reg_awready,
    input  wire [8:0]  s_reg_awaddr,
    input  wire        s_reg_wvalid,
    output wire        s_reg_wready,
    input  wire [31:0] s_reg_wdata,
    output reg         s_reg_bvalid,
    input  wire        s_reg_bready,
    output wire [1:0]  s_reg_bresp,
    input  wire        s_reg_arvalid,
    output wire        s_reg_arready,
    input  wire [8:0]  s_reg_araddr,
    output reg         s_reg_rvalid,
    input  wire        s_reg_rready,
    output reg  [31:0] s_reg_rdata,
    output wire [1:0]  s_reg_rresp,

    output wire        qspi_sck,
    output wire        qspi_cs_n,
    output wire [3:0]  qspi_io_o,
    output wire [3:0]  qspi_io_oe,       // 1 = drive the pin
    input  wire [3:0]  qspi_io_i
);
    localparam QIO  = (READ_MODE == "QUAD_IO");
    localparam QOUT = (READ_MODE == "QUAD_OUT");
    localparam [7:0] RD_CMD   = QIO ? CMD_READ_QUAD_IO : QOUT ? CMD_READ_QUAD_OUT : CMD_READ_SINGLE;
    localparam [5:0] RD_DUMMY = QIO ? DUMMY_QUAD_IO    : QOUT ? DUMMY_QUAD_OUT    : DUMMY_SINGLE;
    localparam [1:0] RD_ALANE = QIO ? 2'd2 : 2'd0;
    localparam [1:0] RD_DLANE = (QIO || QOUT) ? 2'd2 : 2'd0;
    localparam [2:0] NA = ADDR_BYTES;
    localparam [7:0] DIV = CLK_DIV;
    localparam [2:0] RXD = RX_DELAY;

    localparam [3:0] S_DUMMY = 4'd0, S_EXITQ = 4'd1, S_EXITD = 4'd2, S_RESUME = 4'd3, S_INITPOLL = 4'd4,
                     S_IDLE  = 4'd5, S_READ  = 4'd6, S_WREN  = 4'd7, S_WRCHK    = 4'd8, S_CMD = 4'd9,
                     S_POLL  = 4'd10, S_SR1  = 4'd11, S_SR2  = 4'd12, S_ID      = 4'd13;

    reg [3:0]  state;
    reg        sent, ready, done_f, err_f;
    reg        rd_pend;
    reg [31:0] rd_addr;
    reg [2:0]  op;                       // pending / running operation, 0 = none
    reg [31:0] r_addr;
    reg [8:0]  r_len;
    reg [7:0]  r_wsr, sr1, sr2;
    reg [23:0] r_id;
    reg [31:0] rxw;
    reg [7:0]  tidx;

    // ---- transaction request to the pin engine -----------------------------
    reg        q_start, q_csoff, q_hcmd, q_hmode, q_write;
    reg [7:0]  q_cmd, q_mode;
    reg [2:0]  q_naddr;
    reg [31:0] q_addr;
    reg [1:0]  q_al, q_dl;
    reg [5:0]  q_nd;
    reg [8:0]  q_n;
    wire       phy_idle, phy_held, tx_take, rx_valid, phy_done;
    wire [7:0] rx_byte;
    reg  [7:0] tx_byte;

    qspi_phy #(.TARGET(TARGET), .CS_HIGH(CS_HIGH)) u_phy (
        .clk(clk), .rst(rst), .div(DIV), .rxdly(RXD),
        .start(q_start), .more(1'b0), .release_cs(1'b0), .keep(1'b0), .cs_off(q_csoff),
        .has_cmd(q_hcmd), .cmd(q_cmd), .naddr(q_naddr), .addr(q_addr), .alanes(q_al),
        .has_mode(q_hmode), .mode(q_mode), .ndummy(q_nd), .nbytes(q_n), .dlanes(q_dl), .write(q_write),
        .tx_byte(tx_byte), .tx_take(tx_take), .rx_valid(rx_valid), .rx_byte(rx_byte),
        .done(phy_done), .idle(phy_idle), .held(phy_held),
        .sck(qspi_sck), .cs_n(qspi_cs_n), .io_o(qspi_io_o), .io_oe(qspi_io_oe), .io_i(qspi_io_i));

    // ---- page buffer -------------------------------------------------------
    reg [31:0] pbuf [0:63];
    wire       wr_fire = s_reg_awvalid && s_reg_wvalid && !s_reg_bvalid;
    wire       busy    = !ready || (op != 3'd0);
    wire [31:0] pword  = pbuf[tidx[7:2]];
    always @(posedge clk)
        if (wr_fire && s_reg_awaddr[8] && !busy) pbuf[s_reg_awaddr[7:2]] <= s_reg_wdata;
    always @(posedge clk)
        tx_byte <= (state == S_CMD && op == 3'd6) ? r_wsr : pword >> {tidx[1:0], 3'b000};

    // ---- AXI ---------------------------------------------------------------
    assign s_reg_awready = wr_fire;
    assign s_reg_wready  = wr_fire;
    assign s_reg_bresp   = 2'b00;
    assign s_reg_rresp   = 2'b00;
    assign s_reg_arready = s_reg_arvalid && !s_reg_rvalid;
    assign s_mem_rresp   = 2'b00;
    assign s_mem_arready = !rd_pend && !s_mem_rvalid;
    assign s_mem_awready = s_mem_awvalid && s_mem_wvalid && !s_mem_bvalid;
    assign s_mem_wready  = s_mem_awready;
    assign s_mem_bresp   = 2'b10;

    always @(posedge clk) begin
        if (rst) begin
            s_reg_bvalid <= 1'b0; s_reg_rvalid <= 1'b0; s_mem_bvalid <= 1'b0;
        end else begin
            if (wr_fire) s_reg_bvalid <= 1'b1; else if (s_reg_bready) s_reg_bvalid <= 1'b0;
            if (s_reg_arready) s_reg_rvalid <= 1'b1; else if (s_reg_rready) s_reg_rvalid <= 1'b0;
            if (s_mem_awready) s_mem_bvalid <= 1'b1; else if (s_mem_bready) s_mem_bvalid <= 1'b0;
        end
        if (s_reg_arready)
            case (s_reg_araddr[8:2])
                7'h01:   s_reg_rdata <= {8'h0, sr2, sr1, 4'h0, ready, err_f, done_f, busy};
                7'h02:   s_reg_rdata <= r_addr;
                7'h03:   s_reg_rdata <= {23'h0, r_len};
                7'h04:   s_reg_rdata <= {8'h0, r_id};
                7'h05:   s_reg_rdata <= {24'h0, r_wsr};
                default: s_reg_rdata <= 32'h0;
            endcase
    end

    wire page_ok = (r_len != 9'd0) && ({2'b00, r_addr[7:0]} + {1'b0, r_len} <= 10'd256);
    wire ctrl_wr = wr_fire && s_reg_awaddr[8:2] == 7'h00 && s_reg_wdata[2:0] != 3'd0;
    wire ctrl_ok = !busy && (s_reg_wdata[2:0] != 3'd1 || page_ok);

    // ---- main state machine --------------------------------------------------
    wire fin = sent && phy_done;

    always @(posedge clk) begin
        q_start <= 1'b0;
        if (s_mem_rvalid && s_mem_rready) s_mem_rvalid <= 1'b0;
        if (s_mem_arvalid && s_mem_arready) begin rd_pend <= 1'b1; rd_addr <= {s_mem_araddr[31:2], 2'b00}; end
        if (rx_valid) rxw <= {rx_byte, rxw[31:8]};
        if (tx_take) tidx <= tidx + 8'd1;

        if (wr_fire && !s_reg_awaddr[8])
            case (s_reg_awaddr[8:2])
                7'h02: if (!busy) r_addr <= s_reg_wdata;
                7'h03: if (!busy) r_len  <= (s_reg_wdata > 32'd256) ? 9'd0 : s_reg_wdata[8:0];
                7'h05: if (!busy) r_wsr  <= s_reg_wdata[7:0];
                default: ;
            endcase
        if (wr_fire && s_reg_awaddr[8] && busy) err_f <= 1'b1;
        if (ctrl_wr) begin
            if (ctrl_ok) begin op <= s_reg_wdata[2:0]; done_f <= 1'b0; err_f <= 1'b0; end
            else err_f <= 1'b1;
        end

        // issue the transaction that belongs to the current state
        if (state != S_IDLE && !sent && phy_idle) begin
            sent <= 1'b1; q_start <= 1'b1;
            q_csoff <= 1'b0; q_hcmd <= 1'b1; q_hmode <= 1'b0; q_write <= 1'b0;
            q_naddr <= 3'd0; q_nd <= 6'd0; q_n <= 9'd0; q_al <= 2'd0; q_dl <= 2'd0;
            q_mode <= 8'hFF; q_addr <= r_addr; q_cmd <= 8'h05; tidx <= 8'd0;
            case (state)
                S_DUMMY:  begin q_hcmd <= 1'b0; q_csoff <= 1'b1; q_nd <= 6'd8; end
                S_EXITQ, S_EXITD: begin              // leave continuous read mode: all ones
                    q_hcmd <= 1'b0; q_naddr <= 3'd4; q_addr <= 32'hFFFFFFFF; q_hmode <= 1'b1;
                    q_al <= (state == S_EXITQ) ? 2'd2 : 2'd1;
                end
                S_RESUME: q_cmd <= 8'h7A;
                S_INITPOLL, S_WRCHK, S_POLL, S_SR1: q_n <= 9'd1;
                S_SR2:    begin q_cmd <= 8'h35; q_n <= 9'd1; end
                S_ID:     begin q_cmd <= 8'h9F; q_n <= 9'd3; end
                S_WREN:   q_cmd <= 8'h06;
                S_READ: begin
                    q_cmd <= RD_CMD; q_naddr <= NA; q_addr <= rd_addr; q_al <= RD_ALANE;
                    q_hmode <= QIO; q_nd <= RD_DUMMY; q_n <= 9'd4; q_dl <= RD_DLANE;
                end
                S_CMD: case (op)
                    3'd1: begin q_cmd <= PROG_QUAD ? CMD_PROGRAM_QUAD : CMD_PROGRAM; q_naddr <= NA;
                                q_n <= r_len; q_write <= 1'b1; q_dl <= PROG_QUAD ? 2'd2 : 2'd0; end
                    3'd2: begin q_cmd <= CMD_ERASE_SECTOR; q_naddr <= NA; end
                    3'd3: begin q_cmd <= CMD_ERASE_BLOCK;  q_naddr <= NA; end
                    3'd4: q_cmd <= CMD_ERASE_CHIP;
                    default: begin q_cmd <= CMD_WRITE_SR2; q_n <= 9'd1; q_write <= 1'b1; end
                endcase
                default: ;
            endcase
        end

        if (fin) sent <= 1'b0;
        case (state)
            S_DUMMY:  if (fin) state <= S_EXITQ;
            S_EXITQ:  if (fin) state <= S_EXITD;
            S_EXITD:  if (fin) state <= S_RESUME;
            S_RESUME: if (fin) state <= S_INITPOLL;
            S_INITPOLL: if (fin) begin               // wait out an erase cut short by a reset of this logic
                sr1 <= rxw[31:24];
                if (rxw[31:24] == 8'hFF)   begin err_f <= 1'b1; ready <= 1'b1; state <= S_IDLE; end   // no device
                else if (!rxw[24])         begin ready <= 1'b1; state <= S_IDLE; end
            end

            S_IDLE: begin
                if (op != 3'd0)
                    state <= (op == 3'd5) ? S_SR1 : (op == 3'd7) ? S_ID : S_WREN;
                else if (rd_pend && !s_mem_rvalid)
                    state <= S_READ;
            end

            S_READ: if (fin) begin
                s_mem_rdata <= rxw; s_mem_rvalid <= 1'b1; rd_pend <= 1'b0; state <= S_IDLE;
            end

            S_WREN:  if (fin) state <= S_WRCHK;
            S_WRCHK: if (fin) begin
                sr1 <= rxw[31:24];
                if (rxw[25:24] == 2'b10) state <= S_CMD;       // WEL set, not busy
                else begin err_f <= 1'b1; done_f <= 1'b1; op <= 3'd0; state <= S_IDLE; end
            end
            S_CMD:   if (fin) state <= S_POLL;
            S_POLL:  if (fin) begin
                sr1 <= rxw[31:24];
                if (!rxw[24]) begin done_f <= 1'b1; op <= 3'd0; state <= S_IDLE; end
            end

            S_SR1: if (fin) begin sr1 <= rxw[31:24]; state <= S_SR2; end
            S_SR2: if (fin) begin sr2 <= rxw[31:24]; done_f <= 1'b1; op <= 3'd0; state <= S_IDLE; end
            S_ID:  if (fin) begin r_id <= rxw[31:8]; done_f <= 1'b1; op <= 3'd0; state <= S_IDLE; end
            default: state <= S_IDLE;
        endcase

        if (rst) begin
            state <= S_DUMMY; sent <= 1'b0; ready <= 1'b0; done_f <= 1'b0; err_f <= 1'b0; op <= 3'd0;
            rd_pend <= 1'b0; s_mem_rvalid <= 1'b0; q_start <= 1'b0;
            r_addr <= 32'd0; r_len <= 9'd0; r_wsr <= 8'd0; sr1 <= 8'd0; sr2 <= 8'd0; r_id <= 24'd0;
        end
    end
endmodule
