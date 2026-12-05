// x16_audio_mix.v - VERA (PSG + PCM) and YM2151 mixed at VERA's sample rate (x16-k325t).
//
// Ratio: mix = 2 * (psg + pcm) + ym, in 16-bit source units.  Source: the official emulator
// (x16-emulator src/audio.c, "VERA+YM mixing is according to the Developer Board ... mix =
// (psg + pcm) * 2 + ym").  VERA's psg + pcm is the 17-bit sum ahead of its DAC shift
// (vera/rtl/audio/audio.v); IKAOPM's o_EMU_L/R are the 16-bit values ymfm also produces.
//
// Linear with headroom (no limiter, no saturation at the default): the real machine mixes the DAC
// outputs in the analog domain, so the digital mix must not clip either.  out = mix >>> MIX_SHIFT
// (arithmetic shift = floor(mix / 2^MIX_SHIFT), bit-exact linear).  Worst cases (read from the RTL):
//   PSG: 16 channels, signal -32..31 x volume 511 >> 3 = -2044..+1980 each -> -32704..+31680
//   PCM: 16-bit sample x volume 64 >> 6 -> -32768..+32767
//   YM : 16-bit, -32768..+32767
//   mix: 2 x (-65472..+64447) + (-32768..+32767) = -163712..+161661 (19 bits signed)
// MIX_SHIFT = 3 (gain 1/8 = -18.06 dB): -20464..+20207, can never reach full scale.  MIX_SHIFT < 3
// can overflow 16 bits: the output then saturates (kept as a guard) and `clip` pulses.
// The emulator instead scales by 1 and limits (gain cut to 32767/peak, recovery 1/65536 per
// sample); compare levels after removing the fixed MIX_SHIFT gain, and only where its limiter was
// idle.  The YM sample is the latest one at each VERA sample (zero-order hold; the emulator
// interpolates with a 4-tap filter).
`default_nettype none

module x16_audio_mix #(
    parameter integer MIX_SHIFT = 3                 // output gain 2^-MIX_SHIFT; >= 3 never saturates
) (
    input  wire               clk25,
    input  wire signed [16:0] vera_l, vera_r,
    input  wire               vera_strobe,
    input  wire signed [15:0] ym_l, ym_r,          // clk16 domain, held between YM samples
    input  wire               ym_toggle,           // clk16 domain: flips when a new pair is held
    output reg  signed [15:0] out_l = 16'sd0,
    output reg  signed [15:0] out_r = 16'sd0,
    output reg                clip = 1'b0           // a sample saturated (only possible with MIX_SHIFT < 3)
);
    // toggle handshake: the pair is held in clk16 for one YM sample period (64 phiM = 286 clk16) after
    // its toggle; the toggle crosses with two flip-flops, the data are taken one clk25 after the toggle
    // change is seen (>= 2 clk25 after the data settled), so no multi-bit word is sampled while changing.
    (* ASYNC_REG = "TRUE" *) reg [1:0] tg = 2'b00;
    reg tg_d = 1'b0;
    reg signed [15:0] yl2 = 0, yr2 = 0;
    always @(posedge clk25) begin
        tg <= {tg[0], ym_toggle};
        tg_d <= tg[1];
        if (tg[1] != tg_d) begin yl2 <= ym_l; yr2 <= ym_r; end
    end
    wire signed [19:0] ml = ({{3{vera_l[16]}}, vera_l} <<< 1) + {{4{yl2[15]}}, yl2};
    wire signed [19:0] mr = ({{3{vera_r[16]}}, vera_r} <<< 1) + {{4{yr2[15]}}, yr2};
    wire signed [19:0] sl = ml >>> MIX_SHIFT;
    wire signed [19:0] sr = mr >>> MIX_SHIFT;
    function signed [15:0] sat(input signed [19:0] v);
        sat = (v > 20'sd32767) ? 16'sd32767 : (v < -20'sd32768) ? -16'sd32768 : v[15:0];
    endfunction
    function ovf(input signed [19:0] v);
        ovf = (v > 20'sd32767) || (v < -20'sd32768);
    endfunction
    always @(posedge clk25) begin
        clip <= 1'b0;
        if (vera_strobe) begin
            out_l <= sat(sl);
            out_r <= sat(sr);
            clip  <= ovf(sl) || ovf(sr);
        end
    end
endmodule

`default_nettype wire
