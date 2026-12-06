//`default_nettype none
// x16_audio_out.v (x16-k325t, board top 3h) -- the HDMI audio output stage: sys/'s headroom mix
// (VERA rate, 48828.125 Hz, -18 dB) to 48 kHz HDMI samples with the emulator's limiter.
//
// ORDER = 1 (default): resampler first (audio_48k, OSH = 3: the headroom shift undone with 3 more
// fraction bits), then the limiter on the 48 kHz samples themselves.  The limiter's gain is computed
// from the samples it outputs, so no output sample exceeds CEIL, whatever the content.  With the
// limiter first (ORDER = 0, t3g), the band-limited resampler rebuilds inter-sample peaks after the
// limiter: up to +1 dB over the ceiling on the board (XDOD intro), more on other material.  A fixed
// lower threshold would only cover the overshoot that was measured, and would cost loudness on every
// limited passage.  The emulator also limits its output-rate samples.
// The limiter is the emulator's: fast gain cut, slow recovery (+1/65536 per output sample: 1.37 s at
// 48 kHz for the full range; 1.34 s at the VERA rate before).
module x16_audio_out #(
    parameter integer ORDER = 1,
    parameter integer CEIL = 29204
) (
    input  wire               clk25,
    input  wire               rst,
    input  wire               in_strobe,            // VERA rate; in_l / in_r valid in its clock
    input  wire signed [15:0] in_l, in_r,
    output wire               pcm_clken,
    output wire        [15:0] pcm_l, pcm_r,
    output wire               pcm_acr,
    output wire               limiting
);
generate if (ORDER == 1) begin : g_after
    wire               rs_strobe;
    wire signed [23:0] rs_l, rs_r;
    wire        [15:0] unused_l, unused_r;
    wire               unused_clken;
    audio_48k #(.FIR(1), .OSH(3)) rs(.clk25(clk25), .rst(rst), .in_strobe(in_strobe), .in_l(in_l), .in_r(in_r),
        .pcm_clken(unused_clken), .pcm_l(unused_l), .pcm_r(unused_r), .pcm_acr(pcm_acr),
        .out_strobe(rs_strobe), .out_l(rs_l), .out_r(rs_r));
    wire signed [15:0] lo_l, lo_r;
    x16_limiter #(.IW(24), .MIX_SHIFT(0), .LIMIT(1), .CEIL(CEIL)) lim(.clk(clk25), .rst(rst), .in_strobe(rs_strobe),
        .in_l(rs_l), .in_r(rs_r), .out_strobe(pcm_clken), .out_l(lo_l), .out_r(lo_r), .limiting(limiting));
    assign pcm_l = lo_l;
    assign pcm_r = lo_r;
end else begin : g_before
    wire               lim_strobe;
    wire signed [15:0] lim_l, lim_r;
    wire               unused_os;
    wire signed [23:0] unused_ol, unused_or;
    x16_limiter #(.IW(16), .MIX_SHIFT(3), .LIMIT(1), .CEIL(CEIL)) lim(.clk(clk25), .rst(rst), .in_strobe(in_strobe),
        .in_l(in_l), .in_r(in_r), .out_strobe(lim_strobe), .out_l(lim_l), .out_r(lim_r), .limiting(limiting));
    audio_48k #(.FIR(1), .OSH(0)) rs(.clk25(clk25), .rst(rst), .in_strobe(lim_strobe), .in_l(lim_l), .in_r(lim_r),
        .pcm_clken(pcm_clken), .pcm_l(pcm_l), .pcm_r(pcm_r), .pcm_acr(pcm_acr),
        .out_strobe(unused_os), .out_l(unused_ol), .out_r(unused_or));
end endgenerate
endmodule
