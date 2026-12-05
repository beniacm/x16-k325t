// x16_ym.v - YM2151 (IKAOPM, BSD-2, Raki) on the X16 bus (x16-k325t, milestone 2).
// phiM = 3.579545 MHz as a clock enable of clk16 (32-bit phase accumulator: average 3,579,545.0 Hz,
// jitter one clk16 = 62.5 ns).  IKAOPM in FULLY_SYNCHRONOUS mode re-synchronises CS/RD/WR/A0/D with
// two flip-flops and latches a write while CS and WR are low; the strobe here covers the whole
// stretched access (x16_sys adds 3 wait cycles), so each CPU write reaches the chip exactly once.
// Reads return the status register (busy = bit 7, timer flags) as the real chip does at either address.
`default_nettype none

module x16_ym #(parameter [31:0] PHASE_INC = 32'd960880355) (
    input  wire        clk,
    input  wire        rst,
    input  wire        cs,          // $9F40-$9F5F decoded (whole stretched cycle)
    input  wire        final_cyc,   // unused (the strobe spans the stretch); kept for symmetry
    input  wire        cyc_end,
    input  wire        we,
    input  wire        a0,
    input  wire  [7:0] d,
    output wire  [7:0] q,
    output wire        irq_n,
    output reg signed [15:0] left,
    output reg signed [15:0] right,
    output reg               sample_toggle = 1'b0   // flips when a new {left, right} pair is held (for the mixer's domain)
);
    reg [31:0] ph = 32'd0;
    reg        phim_en = 1'b0;
    always @(posedge clk) begin
        {phim_en, ph} <= {1'b0, ph} + {1'b0, PHASE_INC};
    end

    wire signed [15:0] l, r;
    wire ls, rs;
    IKAOPM #(.FULLY_SYNCHRONOUS(1), .FAST_RESET(1), .USE_BRAM(0)) opm(
        .i_EMUCLK(clk), .i_phiM_PCEN_n(!phim_en), .i_IC_n(!rst), .o_phi1(),
        .i_CS_n(!cs), .i_RD_n(!(cs && !we)), .i_WR_n(!(cs && we)), .i_A0(a0),
        .i_D(d), .o_D(q), .o_D_OE(), .o_CT2(), .o_CT1(), .o_IRQ_n(irq_n),
        .o_SH1(), .o_SH2(), .o_SO(),
        .o_EMU_R_SAMPLE(rs), .o_EMU_L_SAMPLE(ls), .o_EMU_R_EX(), .o_EMU_L_EX(),
        .o_EMU_R(r), .o_EMU_L(l));
    reg signed [15:0] l_new = 16'sd0;
    always @(posedge clk) begin
        if (ls) l_new <= l;
        if (rs) begin                       // right comes after left in the YM's output sequence: publish the pair
            left <= l_new; right <= r; sample_toggle <= !sample_toggle;
        end
    end
endmodule

`default_nettype wire
