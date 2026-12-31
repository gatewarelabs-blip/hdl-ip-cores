// -----------------------------------------------------------------------------
// mlkem : ML-KEM (FIPS 203) key generation, encapsulation and decapsulation.
//
//  * K selects the parameter set at build time: 2 = ML-KEM-512, 3 = ML-KEM-768,
//    4 = ML-KEM-1024.
//  * A complete hardware sequencer: no processor or firmware is needed.
//  * All byte strings live in one 1024 x 64-bit buffer (first byte in bits [7:0]),
//    written and read through the host port while the core is idle.
//
//      word address   contents                                        words
//        0            key: dk = dkPKE | ek | H(ek) | z                96*K+12
//        48*K           ek is inside it, starting here                48*K+4
//      400            ciphertext c                                    CT words
//      600            seed d                                          4
//      604            seed z                                          4
//      608            message seed m                                  4
//      612            shared secret K                                 4
//      620..639       internal scratch, cleared after every operation
//
//  * op: 0 KeyGen(d, z) -> key. 1 Encaps(ek, m) -> c, K. 2 Decaps(dk, c) -> K.
//    d, z and m must come from an approved random bit generator outside the core.
//  * error: the FIPS 203 input check failed (encapsulation: ek modulus check;
//    decapsulation: H(ek) stored in dk does not match). K is then all zero.
//  * The clock count of an operation depends only on K, the operation and the public
//    seed rho (rejection sampling of the public matrix). It does not depend on the
//    secrets or on whether a ciphertext is valid. No power or EM protection.
//  * Uses keccak_round.v of the sha3 core.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps
module mlkem #(
    parameter TARGET = "FPGA",          // "FPGA" or "ASIC" (same logic; RAMs are in mlkem_ram)
    parameter integer K = 3
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        start,
    input  wire [1:0]  op,
    output reg         busy,
    output reg         done,            // one clock
    output reg         error,           // valid with done, held until the next start
    input  wire        host_we,
    input  wire [9:0]  host_addr,
    input  wire [63:0] host_wdata,
    output wire [63:0] host_rdata       // one clock after host_addr, while idle
);
    localparam [3:0] DU  = (K == 4) ? 4'd11 : 4'd10;
    localparam [3:0] DV  = (K == 4) ? 4'd5 : 4'd4;
    localparam       E13 = (K == 2);                                   // eta1 = 3
    localparam [9:0] UW  = (K == 4) ? 10'd44 : 10'd40;                 // words per u polynomial
    localparam [9:0] VW  = (K == 4) ? 10'd20 : 10'd16;
    localparam [9:0] CTW = K * UW + VW;
    localparam [9:0] EKO = 48 * K, EKW = 48 * K + 4;
    localparam [9:0] HO  = 96 * K + 4, ZO = 96 * K + 8;
    localparam [9:0] CT = 400, SEED_D = 600, SEED_Z = 604, SEED_M = 608, SS = 612;
    localparam [9:0] KR = 620, TH = 628, MP = 632, KBAR = 636, SCRATCH = 620;
    localparam [2:0] TMP = 4, ACC = 5;
    localparam [2:0] LASTI = K - 1;

    // poly commands (see mlkem_poly)
    localparam [2:0] P_NTT = 0, P_INTT = 1, P_BMUL = 2, P_LOAD = 3, P_CBD = 4, P_REJ = 5, P_STORE = 6, P_WIPE = 7;
    localparam [1:0] WR = 0, ADD = 1, RSUB = 2;
    // sponge modes
    localparam [1:0] SHA3_256 = 0, SHA3_512 = 1, SHAKE128 = 2, SHAKE256 = 3;
    // sequencer commands
    localparam [2:0] C_NONE = 0, C_HASH = 1, C_POLY = 2, C_STORE = 3, C_COPY = 4, C_CMP = 5, C_FILL = 6, C_LOAD = 7;

    // ---------------------------------------------------------------- buffer
    reg         bwe;
    reg  [9:0]  bwa, bra;
    reg  [63:0] bwd;
    wire [63:0] brd;
    mlkem_ram #(.AW(10), .DW(64)) u_buf (.clk(clk), .we(bwe), .waddr(bwa), .wdata(bwd), .raddr(bra), .rdata(brd));
    assign host_rdata = brd;

    // ---------------------------------------------------------------- command registers
    reg [2:0]  cmd;                     // running command
    reg [1:0]  hmode_i;
    reg [9:0]  xa_i, xb_i, xd_i, alen_i, blen_i, dlen_i;
    reg [1:0]  hmode;
    reg [9:0]  xa, xb, xd;              // source a, source b, destination
    reg [9:0]  alen, blen, dlen;
    reg [15:0] tail;
    reg [1:0]  ntail;
    reg        h_poly;                  // hash output goes to the polynomial engine
    reg        cmp_en, sel;
    reg [2:0]  pcmd, sa, sb, sd;
    reg [1:0]  pmode;
    reg [3:0]  pd;
    reg        peta3, pzero;
    reg        cend;                    // command finished

    reg        h_clear;
    reg        h_in_valid;
    wire       h_in_ready, h_out_valid;
    reg        h_out_ready;
    reg  [63:0] h_in;
    reg        h_last;
    reg  [3:0] h_bytes;
    wire [63:0] h_out;
    mlkem_hash u_hash (.clk(clk), .rst(rst), .clear(h_clear), .mode(hmode),
        .in_valid(h_in_valid), .in_ready(h_in_ready), .in_data(h_in), .in_last(h_last), .in_bytes(h_bytes),
        .out_valid(h_out_valid), .out_ready(h_out_ready), .out_data(h_out));

    reg         p_go;
    wire        p_done, p_bad, p_wready, p_ovalid;
    wire [63:0] p_odata;
    reg         wv;                     // word holding register feeding the polynomial engine
    reg  [63:0] wreg;
    mlkem_poly u_poly (.clk(clk), .rst(rst), .go(p_go), .cmd(pcmd), .slot_a(sa), .slot_b(sb), .slot_d(sd),
        .mode(pmode), .d(pd), .eta3(peta3), .zero(pzero), .done(p_done), .bad(p_bad),
        .w_valid(wv), .w_ready(p_wready), .w_data(wreg), .o_valid(p_ovalid), .o_data(p_odata));

    // ---------------------------------------------------------------- sequencer declarations
    localparam [5:0]
        KG_G = 0,  KG_S = 1,  KG_SN = 2,  KG_E = 3,  KG_EN = 4,  KG_A = 5,  KG_M = 6,  KG_T = 7,
        KG_DK = 8, KG_RHO = 9, KG_H = 10, KG_Z = 11,
        EN_Z = 12, EN_CHK = 13, EN_CHK2 = 14, EN_G = 15, EN_SS = 16,
        E_Y = 17,  E_YN = 18, E_A = 19,  E_AM = 20, E_UI = 21, E_E1 = 22, E_U = 23,
        E_T = 24,  E_TM = 25, E_VI = 26, E_E2 = 27, E_MU = 28, E_V = 29,
        DC_Z = 30, DC_H = 31, DC_CMP = 32, DC_CHK = 33, DC_S = 34, DC_U = 35, DC_UN = 36, DC_UM = 37,
        DC_W = 38, DC_V = 39, DC_M = 40, DC_G = 41, DC_J = 42, DC_SEL = 43,
        FIN_B = 44, FIN_P = 45, FIN = 46;

    reg [5:0] pc;
    reg [2:0] i, j;
    reg [1:0] opr;
    reg       wait_c;
    wire      decap = (opr == 2'd2);
    wire      clr_flags = start && !busy;

    // values of the command chosen in this state
    reg [15:0] tail_i;
    reg [1:0]  ntail_i;
    reg        h_poly_i, sel_i;
    reg        cmpw_i;                   // STORE compares instead of writing
    reg [2:0]  pcmd_i, sa_i, sb_i, sd_i;
    reg [1:0]  pmode_i;
    reg [3:0]  pd_i;
    reg        peta3_i, pzero_i;
    reg [5:0]  npc;
    reg [2:0]  ni, nj;
    reg        set_err;

    wire last_i = (i == LASTI);
    wire last_j = (j == LASTI);
    wire [9:0] msrc = decap ? MP : SEED_M;
    wire [2:0] kk = K;

    // ---------------------------------------------------------------- command execution
    reg [1:0]  xs;                      // sub state
    reg [10:0] n;                       // word counter
    reg        absorbing, pend;
    reg [63:0] hold;
    reg        cmp_p;
    reg        diff;                    // re-encrypted ciphertext differs
    reg        hfail;                   // H(ek) check of decapsulation
    wire [10:0] total = alen + blen + (ntail != 2'd0);
    wire        in_a  = (n < alen);
    wire        in_b  = !in_a && (n < alen + blen);

    reg  [2:0]  icmd;                   // command of the current sequencer state
    wire        issue;
    reg         ekbad;                  // a loaded ek coefficient was 3329 or more

    always @* begin
        bwe = 1'b0; bwa = xd; bwd = 64'd0; bra = xa;
        h_in_valid = 1'b0; h_in = brd; h_last = 1'b0; h_bytes = 4'd8; h_out_ready = 1'b0;
        if (!busy) begin
            bwe = host_we; bwa = host_addr; bwd = host_wdata; bra = host_addr;
        end else begin
            case (cmd)
            C_HASH: begin
                bra = in_a ? xa + n[9:0] : xb + (n[9:0] - alen);
                if (absorbing) begin
                    h_in_valid = (xs == 2'd1);
                    h_in = (in_a || in_b) ? brd : {48'd0, tail};
                    h_last = (n == total - 11'd1);
                    h_bytes = (in_a || in_b) ? 4'd8 : {2'd0, ntail};
                end else if (!h_poly) begin
                    h_out_ready = (n < dlen);
                    bwe = h_out_valid && h_out_ready; bwa = xd + n[9:0]; bwd = h_out;
                end else begin
                    h_out_ready = !wv;
                end
            end
            C_LOAD: bra = xa + n[9:0];
            C_STORE: begin
                bra = xd + n[9:0];
                bwe = p_ovalid && !cmp_en; bwa = xd + n[9:0]; bwd = p_odata;
            end
            C_COPY, C_CMP: begin
                bra = (xs == 2'd0) ? xa + n[9:0] : xb + n[9:0];
                bwe = (cmd == C_COPY) && (xs == 2'd2);
                bwa = xd + n[9:0];
                bwd = (brd & {64{sel}}) | (hold & {64{~sel}});
            end
            C_FILL: begin
                bwe = (n < dlen); bwa = xd + n[9:0]; bwd = 64'd0;
            end
            default: ;
            endcase
        end
    end

    always @(posedge clk) begin
        cend <= 1'b0; p_go <= 1'b0; h_clear <= 1'b0; cmp_p <= 1'b0;
        if (cmp_p && brd != hold) diff <= 1'b1;
        if (rst) begin
            cmd <= C_NONE; wv <= 1'b0; diff <= 1'b0; hfail <= 1'b0; ekbad <= 1'b0; absorbing <= 1'b0; pend <= 1'b0;
        end else if (issue) begin
            cmd <= icmd; n <= 11'd0; xs <= 2'd0; wv <= 1'b0; pend <= 1'b0;
            absorbing <= (icmd == C_HASH);
            if (icmd == C_POLY || icmd == C_STORE || icmd == C_LOAD) p_go <= 1'b1;
            hmode <= hmode_i; xa <= xa_i; xb <= xb_i; xd <= xd_i; alen <= alen_i; blen <= blen_i; dlen <= dlen_i;
            tail <= tail_i; ntail <= ntail_i; h_poly <= h_poly_i; sel <= sel_i; cmp_en <= cmpw_i;
            pcmd <= pcmd_i; sa <= sa_i; sb <= sb_i; sd <= sd_i; pmode <= pmode_i; pd <= pd_i;
            peta3 <= peta3_i; pzero <= pzero_i;
        end else begin
            case (cmd)
            C_HASH: begin
                if (absorbing) begin
                    if (xs == 2'd0) xs <= 2'd1;                        // buffer read
                    else if (h_in_ready) begin
                        xs <= 2'd0;
                        if (h_last) begin
                            absorbing <= 1'b0; n <= 11'd0;
                            if (h_poly) p_go <= 1'b1;
                        end else n <= n + 11'd1;
                    end
                end else if (!h_poly) begin
                    if (h_out_valid && h_out_ready) n <= n + 11'd1;
                    if (n == dlen) begin cmd <= C_NONE; cend <= 1'b1; h_clear <= 1'b1; end
                end else begin
                    if (!wv && h_out_valid) begin wreg <= h_out; wv <= 1'b1; end
                    else if (wv && p_wready) wv <= 1'b0;
                    if (p_done) begin cmd <= C_NONE; cend <= 1'b1; h_clear <= 1'b1; wv <= 1'b0; end
                end
            end
            C_LOAD: begin
                if (pend) begin wreg <= brd; wv <= 1'b1; pend <= 1'b0; n <= n + 11'd1; end
                else if (!wv) pend <= 1'b1;
                else if (p_wready) wv <= 1'b0;
                if (p_done) begin
                    cmd <= C_NONE; cend <= 1'b1; wv <= 1'b0; pend <= 1'b0;
                    if (p_bad) ekbad <= 1'b1;
                end
            end
            C_STORE: begin
                if (p_ovalid) begin
                    n <= n + 11'd1;
                    if (cmp_en) begin hold <= p_odata; cmp_p <= 1'b1; end
                end
                if (p_done) begin cmd <= C_NONE; cend <= 1'b1; end
            end
            C_POLY: if (p_done) begin cmd <= C_NONE; cend <= 1'b1; end
            C_COPY, C_CMP: begin
                if (xs == 2'd0) xs <= 2'd1;
                else if (xs == 2'd1) begin hold <= brd; xs <= 2'd2; end
                else begin
                    if (cmd == C_CMP && brd != hold) hfail <= 1'b1;
                    xs <= 2'd0;
                    if (n + 11'd1 == dlen) begin cmd <= C_NONE; cend <= 1'b1; end
                    else n <= n + 11'd1;
                end
            end
            C_FILL: begin
                if (n == dlen) begin cmd <= C_NONE; cend <= 1'b1; end
                else n <= n + 11'd1;
            end
            default: ;
            endcase
        end
        if (clr_flags) begin diff <= 1'b0; hfail <= 1'b0; ekbad <= 1'b0; end
    end

    // ---------------------------------------------------------------- sequencer

    always @* begin
        icmd = C_NONE; npc = pc; ni = i; nj = j; set_err = 1'b0;
        hmode_i = SHA3_256; xa_i = 10'd0; xb_i = 10'd0; xd_i = 10'd0; alen_i = 10'd4; blen_i = 10'd0; dlen_i = 10'd4;
        tail_i = 16'd0; ntail_i = 2'd0; h_poly_i = 1'b0; sel_i = 1'b0; cmpw_i = 1'b0;
        pcmd_i = P_NTT; sa_i = 3'd0; sb_i = 3'd0; sd_i = 3'd0; pmode_i = WR; pd_i = 4'd12;
        peta3_i = 1'b0; pzero_i = 1'b0;
        case (pc)
        // ---- key generation
        KG_G: begin icmd = C_HASH; hmode_i = SHA3_512; xa_i = SEED_D; tail_i = K; ntail_i = 2'd1;
                    xd_i = KR; dlen_i = 10'd8; npc = KG_S; ni = 0; nj = 0; end
        KG_S: begin icmd = C_HASH; hmode_i = SHAKE256; xa_i = KR + 10'd4; tail_i = j; ntail_i = 2'd1;
                    h_poly_i = 1'b1; pcmd_i = P_CBD; sd_i = j; peta3_i = E13; npc = KG_SN; end
        KG_SN: begin icmd = C_POLY; pcmd_i = P_NTT; sd_i = j;
                    if (last_j) begin npc = KG_E; nj = 0; end else begin npc = KG_S; nj = j + 3'd1; end end
        KG_E: begin icmd = C_HASH; hmode_i = SHAKE256; xa_i = KR + 10'd4; tail_i = kk + i; ntail_i = 2'd1;
                    h_poly_i = 1'b1; pcmd_i = P_CBD; sd_i = ACC; peta3_i = E13; npc = KG_EN; end
        KG_EN: begin icmd = C_POLY; pcmd_i = P_NTT; sd_i = ACC; npc = KG_A; nj = 0; end
        KG_A: begin icmd = C_HASH; hmode_i = SHAKE128; xa_i = KR; tail_i = {5'd0, i, 5'd0, j}; ntail_i = 2'd2;
                    h_poly_i = 1'b1; pcmd_i = P_REJ; sd_i = TMP; npc = KG_M; end
        KG_M: begin icmd = C_POLY; pcmd_i = P_BMUL; sa_i = TMP; sb_i = j; sd_i = ACC;
                    if (last_j) npc = KG_T; else begin npc = KG_A; nj = j + 3'd1; end end
        KG_T: begin icmd = C_STORE; pcmd_i = P_STORE; sd_i = ACC; xd_i = EKO + 10'd48 * i;
                    if (last_i) begin npc = KG_DK; nj = 0; end else begin npc = KG_E; ni = i + 3'd1; end end
        KG_DK: begin icmd = C_STORE; pcmd_i = P_STORE; sd_i = j; xd_i = 10'd48 * j;
                    if (last_j) npc = KG_RHO; else nj = j + 3'd1; end
        KG_RHO: begin icmd = C_COPY; xa_i = KR; xb_i = KR; xd_i = EKO + EKO; npc = KG_H; end
        KG_H: begin icmd = C_HASH; hmode_i = SHA3_256; xa_i = EKO; alen_i = EKW; xd_i = HO; npc = KG_Z; end
        KG_Z: begin icmd = C_COPY; xa_i = SEED_Z; xb_i = SEED_Z; xd_i = ZO; npc = FIN_B; end
        // ---- encapsulation
        EN_Z: begin icmd = C_FILL; xd_i = SS; npc = EN_CHK; ni = 0; end
        EN_CHK: begin icmd = C_LOAD; pcmd_i = P_LOAD; sd_i = TMP; xa_i = EKO + 10'd48 * i;
                    if (last_i) npc = EN_CHK2; else ni = i + 3'd1; end
        EN_CHK2: if (ekbad) begin set_err = 1'b1; npc = FIN_B; end
                 else begin icmd = C_HASH; hmode_i = SHA3_256; xa_i = EKO; alen_i = EKW; xd_i = TH; npc = EN_G; end
        EN_G: begin icmd = C_HASH; hmode_i = SHA3_512; xa_i = SEED_M; xb_i = TH; blen_i = 10'd4;
                    xd_i = KR; dlen_i = 10'd8; npc = EN_SS; end
        EN_SS: begin icmd = C_COPY; xa_i = KR; xb_i = KR; xd_i = SS; npc = E_Y; nj = 0; end
        // ---- K-PKE.Encrypt, shared by encapsulation and decapsulation
        E_Y: begin icmd = C_HASH; hmode_i = SHAKE256; xa_i = KR + 10'd4; tail_i = j; ntail_i = 2'd1;
                    h_poly_i = 1'b1; pcmd_i = P_CBD; sd_i = j; peta3_i = E13; npc = E_YN; end
        E_YN: begin icmd = C_POLY; pcmd_i = P_NTT; sd_i = j;
                    if (last_j) begin npc = E_A; ni = 0; nj = 0; end else begin npc = E_Y; nj = j + 3'd1; end end
        E_A: begin icmd = C_HASH; hmode_i = SHAKE128; xa_i = EKO + EKO; tail_i = {5'd0, j, 5'd0, i}; ntail_i = 2'd2;
                    h_poly_i = 1'b1; pcmd_i = P_REJ; sd_i = TMP; npc = E_AM; end
        E_AM: begin icmd = C_POLY; pcmd_i = P_BMUL; sa_i = TMP; sb_i = j; sd_i = ACC; pzero_i = (j == 0);
                    if (last_j) npc = E_UI; else begin npc = E_A; nj = j + 3'd1; end end
        E_UI: begin icmd = C_POLY; pcmd_i = P_INTT; sd_i = ACC; npc = E_E1; end
        E_E1: begin icmd = C_HASH; hmode_i = SHAKE256; xa_i = KR + 10'd4; tail_i = kk + i; ntail_i = 2'd1;
                    h_poly_i = 1'b1; pcmd_i = P_CBD; sd_i = ACC; pmode_i = ADD; npc = E_U; end
        E_U: begin icmd = C_STORE; pcmd_i = P_STORE; sd_i = ACC; pd_i = DU; xd_i = CT + UW * i; cmpw_i = decap;
                    nj = 0; if (last_i) npc = E_T; else begin npc = E_A; ni = i + 3'd1; end end
        E_T: begin icmd = C_LOAD; pcmd_i = P_LOAD; sd_i = TMP; xa_i = EKO + 10'd48 * j; npc = E_TM; end
        E_TM: begin icmd = C_POLY; pcmd_i = P_BMUL; sa_i = TMP; sb_i = j; sd_i = ACC; pzero_i = (j == 0);
                    if (last_j) npc = E_VI; else begin npc = E_T; nj = j + 3'd1; end end
        E_VI: begin icmd = C_POLY; pcmd_i = P_INTT; sd_i = ACC; npc = E_E2; end
        E_E2: begin icmd = C_HASH; hmode_i = SHAKE256; xa_i = KR + 10'd4; tail_i = kk + kk; ntail_i = 2'd1;
                    h_poly_i = 1'b1; pcmd_i = P_CBD; sd_i = ACC; pmode_i = ADD; npc = E_MU; end
        E_MU: begin icmd = C_LOAD; pcmd_i = P_LOAD; sd_i = ACC; pd_i = 4'd1; xa_i = msrc; pmode_i = ADD; npc = E_V; end
        E_V: begin icmd = C_STORE; pcmd_i = P_STORE; sd_i = ACC; pd_i = DV; xd_i = CT + UW * kk; cmpw_i = decap;
                    npc = decap ? DC_SEL : FIN_B; end
        // ---- decapsulation
        DC_Z: begin icmd = C_FILL; xd_i = SS; npc = DC_H; end
        DC_H: begin icmd = C_HASH; hmode_i = SHA3_256; xa_i = EKO; alen_i = EKW; xd_i = TH; npc = DC_CMP; end
        DC_CMP: begin icmd = C_CMP; xa_i = TH; xb_i = HO; npc = DC_CHK; end
        DC_CHK: begin nj = 0; ni = 0; if (hfail) begin set_err = 1'b1; npc = FIN_B; end else npc = DC_S; end
        DC_S: begin icmd = C_LOAD; pcmd_i = P_LOAD; sd_i = j; xa_i = 10'd48 * j;
                    if (last_j) npc = DC_U; else nj = j + 3'd1; end
        DC_U: begin icmd = C_LOAD; pcmd_i = P_LOAD; sd_i = TMP; pd_i = DU; xa_i = CT + UW * i; npc = DC_UN; end
        DC_UN: begin icmd = C_POLY; pcmd_i = P_NTT; sd_i = TMP; npc = DC_UM; end
        DC_UM: begin icmd = C_POLY; pcmd_i = P_BMUL; sa_i = TMP; sb_i = i; sd_i = ACC; pzero_i = (i == 0);
                    if (last_i) npc = DC_W; else begin npc = DC_U; ni = i + 3'd1; end end
        DC_W: begin icmd = C_POLY; pcmd_i = P_INTT; sd_i = ACC; npc = DC_V; end
        DC_V: begin icmd = C_LOAD; pcmd_i = P_LOAD; sd_i = ACC; pd_i = DV; xa_i = CT + UW * kk; pmode_i = RSUB;
                    npc = DC_M; end
        DC_M: begin icmd = C_STORE; pcmd_i = P_STORE; sd_i = ACC; pd_i = 4'd1; xd_i = MP; npc = DC_G; end
        DC_G: begin icmd = C_HASH; hmode_i = SHA3_512; xa_i = MP; xb_i = HO; blen_i = 10'd4;
                    xd_i = KR; dlen_i = 10'd8; npc = DC_J; end
        DC_J: begin icmd = C_HASH; hmode_i = SHAKE256; xa_i = ZO; xb_i = CT; blen_i = CTW; xd_i = KBAR;
                    npc = E_Y; nj = 0; end
        DC_SEL: begin icmd = C_COPY; xa_i = KR; xb_i = KBAR; xd_i = SS; sel_i = diff; npc = FIN_B; end
        // ---- clean up: scratch words, then the polynomial memory
        FIN_B: begin icmd = C_FILL; xd_i = SCRATCH; dlen_i = 10'd20; npc = FIN_P; end
        FIN_P: begin icmd = C_POLY; pcmd_i = P_WIPE; npc = FIN; end
        default: ;
        endcase
    end

    wire step = busy && !wait_c;
    assign issue = step && (pc != FIN) && (icmd != C_NONE);

    always @(posedge clk) begin
        done <= 1'b0;
        if (rst) begin
            busy <= 1'b0; wait_c <= 1'b0; error <= 1'b0; pc <= FIN;
        end else if (!busy) begin
            if (start && op != 2'd3) begin
                busy <= 1'b1; wait_c <= 1'b0; error <= 1'b0; opr <= op; i <= 0; j <= 0;
                pc <= (op == 2'd0) ? KG_G : (op == 2'd1) ? EN_Z : DC_Z;
            end
        end else begin
            if (cend) wait_c <= 1'b0;
            if (step) begin
                if (pc == FIN) begin busy <= 1'b0; done <= 1'b1; end
                else begin
                    pc <= npc; i <= ni; j <= nj;
                    if (set_err) error <= 1'b1;
                    if (issue) wait_c <= 1'b1;
                end
            end
        end
    end
endmodule
