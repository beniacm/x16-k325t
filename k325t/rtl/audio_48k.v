//`default_nettype none
// audio_48k.v (x16-k325t) -- VERA-rate audio (48828.125 Hz, one strobe per 512 clk25) to 48000 Hz
// for HDMI; plus the 1 kHz ACR pulse (N = 6144, CTS = 25000 at 25.000 MHz).
// Output instants: one every 520 5/6 clk25 (+6 per clock, wrap at 3125), on the nearest clk25.
// FIR = 1 (default): polyphase windowed sinc, 32 taps, 33 phases with linear interpolation between
// neighbours (Kaiser beta 9, cutoff 22 kHz; ROM x16_hdmi_fir_rom.v from sys/x16_ym_fir_gen.py hdmi).
// The instant's position is exact: clocks since the newest input sample / 512.  It needs 16 input
// samples after the instant: 16 input periods of latency (0.33 ms).  Folded images of the input stay
// below -55 dB to 16 kHz and -46 dB to 20 kHz (measured on a PCM drum track); flat to 20 kHz.
// FIR = 0: the previous linear interpolation between the last two samples (folds VERA content at f to
// f - 828 Hz: -21 dB at 8-12 kHz, -8 dB at 16-20 kHz, and droops -4 dB at 16-20 kHz).
// in_l / in_r must be valid in the clock after in_strobe.  pcm_clken pulses at 48000 Hz on average
// (computed 133 clocks after each output instant, a fixed offset).
// out_strobe / out_l / out_r: the same samples before the 16-bit saturation, times 2^OSH with OSH more
// fraction bits kept (x16_audio_out feeds them to the limiter: OSH = 3 undoes sys/'s headroom shift).
// pcm_l / pcm_r are the saturated out_l / out_r.
module audio_48k #(parameter integer FIR = 1, parameter integer OSH = 0) (
    input  wire               clk25,
    input  wire               rst,
    input  wire               in_strobe,
    input  wire signed [15:0] in_l,
    input  wire signed [15:0] in_r,
    output reg                pcm_clken = 1'b0,
    output reg         [15:0] pcm_l = 16'd0,
    output reg         [15:0] pcm_r = 16'd0,
    output reg                pcm_acr = 1'b0,
    output reg                out_strobe = 1'b0,
    output reg  signed [23:0] out_l = 24'sd0,
    output reg  signed [23:0] out_r = 24'sd0);
    function [15:0] sat16(input signed [23:0] v);
        sat16 = (v > 24'sd32767) ? 16'h7FFF : (v < -24'sd32768) ? 16'h8000 : v[15:0];
    endfunction

    reg         [12:0] out_acc = 13'd0;
    reg         [14:0] acr_cnt = 15'd0;
    reg                strobe_d = 1'b0;
    wire               tick = out_acc >= 13'd3119;     // an output instant
    always @(posedge clk25) begin
        if (rst) begin
            out_acc <= 13'd0; acr_cnt <= 15'd0; pcm_acr <= 1'b0; strobe_d <= 1'b0;
        end else begin
            strobe_d <= in_strobe;
            out_acc <= tick ? out_acc + 13'd6 - 13'd3125 : out_acc + 13'd6;
            pcm_acr <= 1'b0;
            if (acr_cnt == 15'd24999) begin acr_cnt <= 15'd0; pcm_acr <= 1'b1; end
            else acr_cnt <= acr_cnt + 15'd1;
        end
    end

generate if (FIR == 0) begin : g_lin
    reg  signed [15:0] x0_l = 0, x1_l = 0, x0_r = 0, x1_r = 0;
    reg         [8:0]  since = 9'd0;
    wire signed [16:0] d_l = x1_l - x0_l;
    wire signed [16:0] d_r = x1_r - x0_r;
    wire signed [26:0] p_l = d_l * $signed({1'b0, since});
    wire signed [26:0] p_r = d_r * $signed({1'b0, since});
    always @(posedge clk25) begin
        if (rst) begin
            x0_l <= 0; x1_l <= 0; x0_r <= 0; x1_r <= 0; since <= 9'd0;
            pcm_clken <= 1'b0; pcm_l <= 16'd0; pcm_r <= 16'd0;
        end else begin
            if (strobe_d) begin
                x0_l <= x1_l; x1_l <= in_l;
                x0_r <= x1_r; x1_r <= in_r;
                since <= 9'd0;
            end else if (since != 9'd511) begin
                since <= since + 9'd1;
            end
            pcm_clken <= 1'b0; out_strobe <= 1'b0;
            if (tick) begin
                pcm_clken <= 1'b1; out_strobe <= 1'b1;
                pcm_l     <= sat16(($signed({x0_l[15], x0_l}) + $signed(p_l[25:9])) <<< OSH);
                pcm_r     <= sat16(($signed({x0_r[15], x0_r}) + $signed(p_r[25:9])) <<< OSH);
                out_l     <= ($signed({{8{x0_l[15]}}, x0_l}) + $signed(p_l[25:9])) <<< OSH;
                out_r     <= ($signed({{8{x0_r[15]}}, x0_r}) + $signed(p_r[25:9])) <<< OSH;
            end
        end
    end
end else begin : g_fir
    // history (newest at wp - 1; 64 entries: an input during a computation never overwrites one in use)
    reg signed [15:0] hl [0:63];
    reg signed [15:0] hr [0:63];
    reg [5:0] wp = 6'd0;
    reg [9:0] since = 10'd0;
    integer i;
    initial for (i = 0; i < 64; i = i + 1) begin hl[i] = 16'sd0; hr[i] = 16'sd0; end
    always @(posedge clk25) begin
        if (strobe_d) begin hl[wp] <= in_l; hr[wp] <= in_r; wp <= wp + 6'd1; since <= 10'd0; end
        else if (since != 10'd1023) since <= since + 10'd1;
    end
    reg [10:0] rom_a = 11'd0;
    wire signed [17:0] rom_q;
    x16_hdmi_fir_rom coefs(.clk(clk25), .a(rom_a), .q(rom_q));

    reg        run = 1'b0, ch = 1'b0, pass = 1'b0;
    reg [4:0]  j = 5'd0, p0 = 5'd0;
    reg [5:0]  base = 6'd0;
    reg [7:0]  a = 8'd0;
    reg        v1 = 1'b0, v2 = 1'b0, v3 = 1'b0, last1 = 1'b0, last2 = 1'b0, last3 = 1'b0;
    reg        ch1 = 1'b0, ch2 = 1'b0, ch3 = 1'b0, pass1 = 1'b0, pass2 = 1'b0, pass3 = 1'b0;
    reg signed [15:0] x1 = 16'sd0, x2 = 16'sd0;
    reg signed [33:0] prod = 34'sd0;
    reg signed [39:0] acc = 40'sd0;
    reg signed [23:0] y0l = 0, y1l = 0, y0r = 0, y1r = 0;
    reg        fin = 1'b0, fin_d = 1'b0;
    localparam signed [39:0] RND = 40'sd1 <<< (15 - OSH);
    wire [9:0] sc = (since > 10'd511) ? 10'd511 : since;   // position in 1/512 of an input period
    always @(posedge clk25) begin
        if (tick && !run) begin
            run <= 1'b1; ch <= 1'b0; pass <= 1'b0; j <= 5'd0;
            base <= wp - 6'd1; p0 <= sc[8:4]; a <= {sc[3:0], 4'b0000};
        end else if (run) begin
            j <= j + 5'd1;
            if (j == 5'd31) begin
                pass <= !pass;
                if (pass) begin ch <= !ch; if (ch) run <= 1'b0; end
            end
        end
        rom_a <= {(run ? ({1'b0, p0} + {5'd0, pass}) : 6'd0), 5'd0} + {6'd0, (run ? j : 5'd0)};
        v1 <= run; last1 <= run && j == 5'd31; ch1 <= ch; pass1 <= pass;
        x1 <= ch ? hr[base - {1'b0, j}] : hl[base - {1'b0, j}];
        v2 <= v1; last2 <= last1; ch2 <= ch1; pass2 <= pass1; x2 <= x1;
        v3 <= v2; last3 <= last2; ch3 <= ch2; pass3 <= pass2;
        prod <= x2 * rom_q;
        fin <= 1'b0;
        if (v3) begin
            if (last3) begin
                if (!ch3 && !pass3) y0l <= (acc + prod + RND) >>> (16 - OSH);
                if (!ch3 &&  pass3) y1l <= (acc + prod + RND) >>> (16 - OSH);
                if ( ch3 && !pass3) y0r <= (acc + prod + RND) >>> (16 - OSH);
                if ( ch3 &&  pass3) begin y1r <= (acc + prod + RND) >>> (16 - OSH); fin <= 1'b1; end
                acc <= 40'sd0;
            end else acc <= acc + prod;
        end
    end
    wire signed [24:0] dlt_l = y1l - y0l, dlt_r = y1r - y0r;
    wire signed [33:0] il = dlt_l * $signed({1'b0, a});
    wire signed [33:0] ir = dlt_r * $signed({1'b0, a});
    wire signed [23:0] fl = y0l + (il >>> 8), fr = y0r + (ir >>> 8);
    always @(posedge clk25) begin
        fin_d <= fin;
        pcm_clken <= 1'b0; out_strobe <= 1'b0;
        if (rst) begin
            pcm_l <= 16'd0; pcm_r <= 16'd0; out_l <= 24'sd0; out_r <= 24'sd0;
        end else if (fin_d) begin
            pcm_clken <= 1'b1; out_strobe <= 1'b1;
            pcm_l <= sat16(fl); pcm_r <= sat16(fr);
            out_l <= fl; out_r <= fr;
        end
    end
end endgenerate
endmodule
