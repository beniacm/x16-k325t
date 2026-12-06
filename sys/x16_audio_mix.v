// x16_audio_mix.v - VERA (PSG + PCM) and YM2151 mixed at VERA's sample rate (x16-k325t).
//
// Ratio: mix = 2 * (psg + pcm) + ym, in 16-bit source units.  Source: the official emulator
// (x16-emulator src/audio.c, "VERA+YM mixing is according to the Developer Board ... mix =
// (psg + pcm) * 2 + ym").  VERA's psg + pcm is the 17-bit sum ahead of its DAC shift
// (vera/rtl/audio/audio.v); IKAOPM's o_EMU_L/R are the 16-bit values ymfm also produces.
//
// YM rate conversion (YM_FIR = 1, default): the YM delivers a sample pair every 64 phiM (55,930 Hz);
// VERA's rate is 48,828 Hz.  Holding the latest YM sample at each VERA sample (YM_FIR = 0, the previous
// design) folds the YM's images at 55,930 +- f down to |7,102 -+ f| Hz: for FM drums (broadband
// 2-12 kHz) the folded part is only 4-12 dB below the signal (measured on the FM drums of a demo soundtrack).
// Instead a polyphase windowed-sinc filter (32 taps, Kaiser beta 9, cutoff 21 kHz, 33 phases with
// linear interpolation between neighbours, ROM x16_ym_fir_rom.v made by x16_ym_fir_gen.py) computes the YM
// value at each VERA sample instant from the last 32 YM samples: folded energy below -55 dB in every
// band to 20 kHz (the emulator's 4-tap filter: -20..-33 dB).  The instant is measured: clk25 cycles since
// the newest YM sample arrived, in units of the YM period (446.98 clk25).  The filter needs 16 YM samples
// after the instant (latency 16 - u periods, ~0.28 ms), so VERA's samples are delayed by 14 of its
// periods (0.287 ms) to keep the sources aligned.  One VERA sample is computed per strobe (128 MAC
// cycles of 512); out_l / out_r change once per strobe, before the next one.
//
// Linear with headroom (no limiter, no saturation at the default): the real machine mixes the DAC
// outputs in the analog domain, so the digital mix must not clip either.  out = mix >>> MIX_SHIFT
// (arithmetic shift = floor(mix / 2^MIX_SHIFT), bit-exact linear).  Worst cases (read from the RTL):
//   PSG: 16 channels, signal -32..31 x volume 511 >> 3 = -2044..+1980 each -> -32704..+31680
//   PCM: 16-bit sample x volume 64 >> 6 -> -32768..+32767
//   YM : 16-bit, -32768..+32767 (after the filter's overshoot at most +-36,000, kept in 17 bits)
//   mix: 2 x (-65472..+64447) + (-36000..+36000) = -166944..+164894 (19 bits signed)
// MIX_SHIFT = 3 (gain 1/8 = -18.06 dB): -20868..+20612, can never reach full scale.  MIX_SHIFT < 3
// can overflow 16 bits: the output then saturates (kept as a guard) and `clip` pulses.
`default_nettype none

module x16_audio_mix #(
    parameter integer MIX_SHIFT = 3,                // output gain 2^-MIX_SHIFT; >= 3 never saturates
    parameter integer YM_FIR    = 1                 // 1: band-limited YM resampler; 0: hold (aliases)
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
    wire ynew = tg[1] != tg_d;
    always @(posedge clk25) begin
        tg <= {tg[0], ym_toggle};
        tg_d <= tg[1];
        if (ynew) begin yl2 <= ym_l; yr2 <= ym_r; end
    end

    function signed [15:0] sat(input signed [19:0] v);
        sat = (v > 20'sd32767) ? 16'sd32767 : (v < -20'sd32768) ? -16'sd32768 : v[15:0];
    endfunction
    function ovf(input signed [19:0] v);
        ovf = (v > 20'sd32767) || (v < -20'sd32768);
    endfunction

generate if (YM_FIR == 0) begin : g_hold
    // the previous design: the latest YM pair at each VERA sample
    wire signed [19:0] ml = ({{3{vera_l[16]}}, vera_l} <<< 1) + {{4{yl2[15]}}, yl2};
    wire signed [19:0] mr = ({{3{vera_r[16]}}, vera_r} <<< 1) + {{4{yr2[15]}}, yr2};
    wire signed [19:0] sl = ml >>> MIX_SHIFT;
    wire signed [19:0] sr = mr >>> MIX_SHIFT;
    always @(posedge clk25) begin
        clip <= 1'b0;
        if (vera_strobe) begin
            out_l <= sat(sl);
            out_r <= sat(sr);
            clip  <= ovf(sl) || ovf(sr);
        end
    end
end else begin : g_fir
    // ---- history of the YM pairs (newest at wp - 1; 64 entries so that an arrival during a computation
    // never overwrites one of the 32 in use) and the clk25 count since the newest
    reg signed [15:0] hl [0:63];
    reg signed [15:0] hr [0:63];
    reg [5:0] wp = 6'd0;
    reg [9:0] since = 10'd1023;
    integer i;
    initial for (i = 0; i < 64; i = i + 1) begin hl[i] = 16'sd0; hr[i] = 16'sd0; end
    always @(posedge clk25) begin
        if (tg[1] != tg_d) begin               // the pair arrives one clock later in yl2 / yr2: take it from the inputs
            hl[wp] <= ym_l; hr[wp] <= ym_r; wp <= wp + 6'd1; since <= 10'd0;
        end else if (since != 10'd1023) since <= since + 10'd1;
    end

    // ---- coefficient ROM: 33 phases x 32 taps, Q16, 18 bit (x16_ym_fir_rom.v, generated)
    reg [10:0] rom_a = 11'd0;
    wire signed [17:0] rom_q;
    x16_ym_fir_rom coefs(.clk(clk25), .a(rom_a), .q(rom_q));

    // ---- VERA delay line: 14 samples (keeps VERA and the filtered YM aligned)
    reg signed [16:0] dl [0:13];
    reg signed [16:0] dr [0:13];
    initial for (i = 0; i < 14; i = i + 1) begin dl[i] = 17'sd0; dr[i] = 17'sd0; end
    always @(posedge clk25) if (vera_strobe) begin
        dl[0] <= vera_l; dr[0] <= vera_r;
        for (i = 1; i < 14; i = i + 1) begin dl[i] <= dl[i - 1]; dr[i] <= dr[i - 1]; end
    end

    // ---- sequencer: per strobe, channel (L, R) x pass (phase p0, p0 + 1) x 32 taps
    // instant u = since / 446.98 YM periods, in 1/256 of a phase: since * 32 * 256 / 446.9837 = since * 18.327
    localparam [31:0] KQ = 32'd1201099;               // round(2^16 * 8192 / 446.9837)
    reg        run = 1'b0;
    reg        ch = 1'b0, pass = 1'b0;
    reg [4:0]  j = 5'd0;
    reg [5:0]  base = 6'd0;                           // index of the newest sample at the strobe
    reg [4:0]  p0 = 5'd0;
    reg [7:0]  a = 8'd0;
    reg signed [16:0] vl_hold = 17'sd0, vr_hold = 17'sd0;
    // pipeline: stage 1 = ROM address + history sample; stage 2 = ROM data; stage 3 = product; then accumulate
    reg        v1 = 1'b0, v2 = 1'b0, v3 = 1'b0, last1 = 1'b0, last2 = 1'b0, last3 = 1'b0;
    reg        ch1 = 1'b0, ch2 = 1'b0, ch3 = 1'b0, pass1 = 1'b0, pass2 = 1'b0, pass3 = 1'b0;
    reg signed [15:0] x1 = 16'sd0, x2 = 16'sd0;
    reg signed [33:0] prod = 34'sd0;
    reg signed [39:0] acc = 40'sd0;
    reg signed [23:0] y0l = 0, y1l = 0, y0r = 0, y1r = 0;   // filter results, Q16 rounded to integer (>>> 16)
    reg        fin = 1'b0;
    wire [9:0] since_c = since;
    wire [41:0] pos_w = since_c * KQ;                 // Q16 of the position in 1/256 phase
    wire [25:0] pos_q8 = pos_w[41:16];
    wire [12:0] pos_c = (pos_q8 > 26'd8191) ? 13'd8191 : pos_q8[12:0];
    always @(posedge clk25) begin
        // stage 0
        if (vera_strobe && !run) begin
            run <= 1'b1; ch <= 1'b0; pass <= 1'b0; j <= 5'd0;
            base <= wp - 6'd1;
            p0 <= pos_c[12:8]; a <= pos_c[7:0];
            vl_hold <= dl[13]; vr_hold <= dr[13];      // VERA sample 14 periods old (before this strobe's shift)
        end else if (run) begin
            j <= j + 5'd1;
            if (j == 5'd31) begin
                pass <= !pass;
                if (pass) begin ch <= !ch; if (ch) run <= 1'b0; end
            end
        end
        // stage 1: ROM address and the history sample of this tap
        rom_a <= {(run ? ({1'b0, p0} + {5'd0, pass}) : 6'd0), 5'd0} + {6'd0, (run ? j : 5'd0)};
        v1 <= run; last1 <= run && j == 5'd31; ch1 <= ch; pass1 <= pass;
        x1 <= ch ? hr[base - {1'b0, j}] : hl[base - {1'b0, j}];
        // stage 2: ROM data (rom_q is registered from rom_a in this clock)
        v2 <= v1; last2 <= last1; ch2 <= ch1; pass2 <= pass1; x2 <= x1;
        // stage 3: product
        v3 <= v2; last3 <= last2; ch3 <= ch2; pass3 <= pass2;
        prod <= x2 * rom_q;
        // accumulate; at the last tap round Q16 to an integer sample
        fin <= 1'b0;
        if (v3) begin
            if (last3) begin
                if (!ch3 && !pass3) y0l <= (acc + prod + 40'sd32768) >>> 16;
                if (!ch3 &&  pass3) y1l <= (acc + prod + 40'sd32768) >>> 16;
                if ( ch3 && !pass3) y0r <= (acc + prod + 40'sd32768) >>> 16;
                if ( ch3 &&  pass3) begin y1r <= (acc + prod + 40'sd32768) >>> 16; fin <= 1'b1; end
                acc <= 40'sd0;
            end else acc <= acc + prod;
        end
    end
    // interpolate between the two phases, then mix
    wire signed [24:0] dlt_l = y1l - y0l, dlt_r = y1r - y0r;
    wire signed [33:0] il = dlt_l * $signed({1'b0, a});
    wire signed [33:0] ir = dlt_r * $signed({1'b0, a});
    wire signed [23:0] fl = y0l + (il >>> 8), fr = y0r + (ir >>> 8);
    wire signed [16:0] ymf_l = (fl > 24'sd65535) ? 17'sd65535 : (fl < -24'sd65535) ? -17'sd65535 : fl[16:0];
    wire signed [16:0] ymf_r = (fr > 24'sd65535) ? 17'sd65535 : (fr < -24'sd65535) ? -17'sd65535 : fr[16:0];
    wire signed [19:0] ml = ({{3{vl_hold[16]}}, vl_hold} <<< 1) + {{3{ymf_l[16]}}, ymf_l};
    wire signed [19:0] mr = ({{3{vr_hold[16]}}, vr_hold} <<< 1) + {{3{ymf_r[16]}}, ymf_r};
    wire signed [19:0] sl = ml >>> MIX_SHIFT;
    wire signed [19:0] sr = mr >>> MIX_SHIFT;
    reg fin_d = 1'b0;
    always @(posedge clk25) begin
        clip <= 1'b0;
        fin_d <= fin;                                  // y1r is registered with fin: use it one clock later
        if (fin_d) begin
            out_l <= sat(sl);
            out_r <= sat(sr);
            clip  <= ovf(sl) || ovf(sr);
        end
    end
end endgenerate
endmodule

`default_nettype wire
