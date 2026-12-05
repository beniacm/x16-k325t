//`default_nettype none
// Port (x16-k325t): behavioural equivalent of the iCE40 MAC16 in 8x8 mode that upstream used
// (two unsigned 8x8 products, multiplier outputs not registered).

module video_modulator_mult_u8xu8_pair (
    input  wire        clk,

    input  wire [7:0]  input_1a_8,
    input  wire [7:0]  input_1b_8,
    input  wire [7:0]  input_2a_8,
    input  wire [7:0]  input_2b_8,

    output wire [15:0] output_1_16,
    output wire [15:0] output_2_16);

    assign output_1_16 = input_1a_8 * input_1b_8;
    assign output_2_16 = input_2a_8 * input_2b_8;

endmodule
