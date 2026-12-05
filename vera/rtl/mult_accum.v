//`default_nettype none
// Port (x16-k325t): behavioural equivalent of the iCE40 MAC16 ("pmi_dsp") configuration that
// upstream used: signed 16x16 multiply, no input/pipeline registers, 32-bit accumulator
// register (top+bottom output registers, cascaded carry), adder output not registered.
//   mult_enabled = 0 : OLOAD -> the accumulator input is {B, A} (the cache passes through)
//   accumulate   = 1 : the accumulator register takes the adder value (else OHOLD)
//   reset_accum  = 1 : the accumulator reads as 0 (MAC16 ORST is asynchronous; reset_accum is
//                      a register output, so forcing the value and clearing on the clock edge
//                      is cycle-equivalent and avoids an asynchronous reset)
//   add_or_sub   = 1 : accumulator - product, else accumulator + product
// The product is written as a plain signed multiply so Vivado infers a DSP48E1; the 32-bit
// accumulator stays in fabric (or is absorbed by the DSP P register, Vivado's choice).

module mult_accum (
    input  wire        clk,

    input  wire [15:0] input_a_16,
    input  wire [15:0] input_b_16,
    input  wire        mult_enabled,
    input  wire        reset_accum,
    input  wire        accumulate,
    input  wire        add_or_sub,

    output wire [31:0] output_32);

    wire signed [31:0] product = $signed(input_a_16) * $signed(input_b_16);

    reg  [31:0] accum_r = 32'd0;
    wire [31:0] accum   = reset_accum ? 32'd0 : accum_r;
    wire [31:0] sum     = add_or_sub ? (accum - product) : (accum + product);
    wire [31:0] result  = mult_enabled ? sum : {input_b_16, input_a_16};

    always @(posedge clk) begin
        if (reset_accum)
            accum_r <= 32'd0;
        else if (accumulate)
            accum_r <= result;
    end

    assign output_32 = result;

endmodule
