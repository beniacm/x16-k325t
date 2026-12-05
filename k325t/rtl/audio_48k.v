//`default_nettype none
// audio_48k.v (x16-k325t) -- VERA-rate audio (48828.125 Hz, one strobe per 512 clk25) to 48000 Hz
// for HDMI, by linear interpolation; plus the 1 kHz ACR pulse (N = 6144, CTS = 25000 at 25.000 MHz).
// Same method as milestone 1 (m1_core.v): an output instant every 520 5/6 clk25 (+6 per clock, wrap
// at 3125); output = the line between the last two input samples at (clocks since the newer one)/512,
// i.e. one input period of delay.  in_l / in_r must be valid in the clock after in_strobe.
module audio_48k (
    input  wire               clk25,
    input  wire               rst,
    input  wire               in_strobe,
    input  wire signed [15:0] in_l,
    input  wire signed [15:0] in_r,
    output reg                pcm_clken = 1'b0,
    output reg         [15:0] pcm_l = 16'd0,
    output reg         [15:0] pcm_r = 16'd0,
    output reg                pcm_acr = 1'b0);

    reg  signed [15:0] x0_l = 0, x1_l = 0, x0_r = 0, x1_r = 0;
    reg         [8:0]  since = 9'd0;
    reg         [12:0] out_acc = 13'd0;
    reg         [14:0] acr_cnt = 15'd0;
    reg                strobe_d = 1'b0;
    wire signed [16:0] d_l = x1_l - x0_l;
    wire signed [16:0] d_r = x1_r - x0_r;
    wire signed [26:0] p_l = d_l * $signed({1'b0, since});
    wire signed [26:0] p_r = d_r * $signed({1'b0, since});

    always @(posedge clk25) begin
        if (rst) begin
            x0_l <= 0; x1_l <= 0; x0_r <= 0; x1_r <= 0; since <= 9'd0; strobe_d <= 1'b0;
            out_acc <= 13'd0; pcm_clken <= 1'b0; pcm_l <= 16'd0; pcm_r <= 16'd0;
            acr_cnt <= 15'd0; pcm_acr <= 1'b0;
        end else begin
            strobe_d <= in_strobe;
            if (strobe_d) begin
                x0_l <= x1_l; x1_l <= in_l;
                x0_r <= x1_r; x1_r <= in_r;
                since <= 9'd0;
            end else if (since != 9'd511) begin
                since <= since + 9'd1;
            end
            pcm_clken <= 1'b0;
            if (out_acc >= 13'd3119) begin
                out_acc   <= out_acc + 13'd6 - 13'd3125;
                pcm_clken <= 1'b1;
                pcm_l     <= x0_l + p_l[24:9];
                pcm_r     <= x0_r + p_r[24:9];
            end else begin
                out_acc <= out_acc + 13'd6;
            end
            pcm_acr <= 1'b0;
            if (acr_cnt == 15'd24999) begin acr_cnt <= 15'd0; pcm_acr <= 1'b1; end
            else acr_cnt <= acr_cnt + 15'd1;
        end
    end
endmodule
