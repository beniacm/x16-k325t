//`default_nettype none
// x16_limiter.v (x16-k325t, board top 3) -- the official emulator's output stage on the board.
//
// sys/ (c45831e) mixes linearly with headroom: out = (2 * (psg + pcm) + ym) >>> MIX_SHIFT, MIX_SHIFT = 3
// (-18.06 dB, never clips).  The X16 emulator plays the same mix at gain 1 and limits it
// (x16-emulator src/audio.c): amp = max(|L|, |R|); if amp > 32767: limiter = min(limiter, (32767 << 16)
// / amp); out = (mix * limiter) >> 16; limiter += 1 per sample up to 1 << 16.  This stage undoes the
// shift (<<< MIX_SHIFT) and applies exactly that limiter, so the HDMI output has the emulator's
// loudness (typical material +18 dB against the raw headroom mix) and its behaviour on loud
// passages (a fast gain cut, a slow recovery: 1/65536 per sample, ~1.3 s for the full range) instead
// of hard clipping.  LIMIT = 0: pass-through (the headroom mix as it is).
// One sample per in_strobe (VERA's 48828 Hz, every 512 clk25); the division takes 17 clocks.
module x16_limiter #(
    parameter integer MIX_SHIFT = 3,
    parameter integer LIMIT = 1,
    parameter integer CEIL = 29204          // limiter ceiling: 32767 = the emulator exactly; 29204 =
                                            // -1 dBFS, so the output never reaches full scale
                                            // (the board check wants zero full-scale samples)
) (
    input  wire               clk,
    input  wire               rst,
    input  wire               in_strobe,
    input  wire signed [15:0] in_l, in_r,
    output reg                out_strobe = 1'b0,
    output reg  signed [15:0] out_l = 16'sd0, out_r = 16'sd0,
    output reg                limiting = 1'b0          // the gain is below 1 (diagnostics)
);
    reg signed [19:0] ml = 20'sd0, mr = 20'sd0;
    reg  [16:0] lim = 17'h10000;                        // gain, 1.16 fixed point (<= 1.0)
    reg  [19:0] amp = 20'd0;
    reg  [35:0] rem = 36'd0;                            // restoring division (32767 << 16) / amp
    reg  [15:0] quo = 16'd0;
    reg   [4:0] bitn = 5'd0;
    localparam S_IDLE = 2'd0, S_AMP = 2'd1, S_DIV = 2'd2, S_OUT = 2'd3;
    reg   [1:0] st = S_IDLE;
    wire [19:0] al = ml[19] ? -ml : ml, ar = mr[19] ? -mr : mr;
    wire [19:0] amax = (al > ar) ? al : ar;
    wire [35:0] dsh = {16'd0, amp} << bitn;

    function signed [15:0] sat16(input signed [37:0] v);
        sat16 = (v > 38'sd32767) ? 16'sd32767 : (v < -38'sd32768) ? -16'sd32768 : v[15:0];
    endfunction
    wire signed [37:0] pl = ml * $signed({1'b0, lim}), pr = mr * $signed({1'b0, lim});

    always @(posedge clk) begin
        out_strobe <= 1'b0;
        if (rst) begin
            st <= S_IDLE; lim <= 17'h10000; limiting <= 1'b0;
        end else if (LIMIT == 0) begin
            if (in_strobe) begin out_l <= in_l; out_r <= in_r; out_strobe <= 1'b1; end
        end else case (st)
            S_IDLE: if (in_strobe) begin
                ml <= {{4{in_l[15]}}, in_l} <<< MIX_SHIFT;
                mr <= {{4{in_r[15]}}, in_r} <<< MIX_SHIFT;
                st <= S_AMP;
            end
            S_AMP: begin
                amp <= amax;
                if (amax > CEIL) begin
                    rem <= CEIL << 16; quo <= 16'd0; bitn <= 5'd15; st <= S_DIV;
                end else st <= S_OUT;
            end
            S_DIV: begin                                 // quotient bit bitn (15 .. 0)
                if (rem >= dsh) begin
                    rem <= rem - dsh;
                    quo <= quo | (16'd1 << bitn);
                end
                if (bitn == 5'd0) st <= S_OUT; else bitn <= bitn - 5'd1;
                if (bitn == 5'd0) begin
                    // min(new, old), applied to this sample (the emulator's order)
                    if ({1'b0, (rem >= dsh) ? (quo | 16'd1) : quo} < lim)
                        lim <= {1'b0, (rem >= dsh) ? (quo | 16'd1) : quo};
                end
            end
            S_OUT: begin
                out_l <= sat16(pl >>> 16);
                out_r <= sat16(pr >>> 16);
                out_strobe <= 1'b1;
                limiting <= lim < 17'h10000;
                if (lim < 17'h10000) lim <= lim + 17'd1;
                st <= S_IDLE;
            end
        endcase
    end
endmodule
