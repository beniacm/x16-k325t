// Reference-side models of the Lattice iCE40UP primitives that upstream VERA instantiates.
// They map the Radiant primitive names onto the independent yosys iCE40 simulation models
// (SB_SPRAM256KA, SB_MAC16, SB_RAM40_4K from yosys share/ice40/cells_sim.v), so the
// unmodified upstream RTL can be simulated next to our port.  Used ONLY by the differential
// test (sim/vdiff); never part of the port.

// SP256K (Radiant) = SB_SPRAM256KA (iCEcube2/yosys): 16K x 16 single-port RAM, nibble write mask.
module SP256K (
    input  wire        CK,
    input  wire [13:0] AD,
    input  wire [15:0] DI,
    output wire [15:0] DO,
    input  wire  [3:0] MASKWE,
    input  wire        WE,
    input  wire        CS,
    input  wire        STDBY,
    input  wire        SLEEP,
    input  wire        PWROFF_N);
    SB_SPRAM256KA m (
        .ADDRESS(AD), .DATAIN(DI), .MASKWREN(MASKWE), .WREN(WE), .CHIPSELECT(CS),
        .CLOCK(CK), .STANDBY(STDBY), .SLEEP(SLEEP), .POWEROFF(PWROFF_N), .DATAOUT(DO));
endmodule

// pmi_dsp as instantiated by upstream VERA: the iCE40 MAC16 port list and parameter names.
// Parameters not set by VERA keep the MAC16 defaults (all pipeline registers off).
module pmi_dsp #(
    parameter [0:0] NEG_TRIGGER = 0,
    parameter [0:0] C_REG = 0, parameter [0:0] A_REG = 0, parameter [0:0] B_REG = 0, parameter [0:0] D_REG = 0,
    parameter [0:0] TOP_8x8_MULT_REG = 0, parameter [0:0] BOT_8x8_MULT_REG = 0,
    parameter [0:0] PIPELINE_16x16_MULT_REG1 = 0, parameter [0:0] PIPELINE_16x16_MULT_REG2 = 0,
    parameter [1:0] TOPOUTPUT_SELECT = 0, parameter [1:0] TOPADDSUB_LOWERINPUT = 0,
    parameter [0:0] TOPADDSUB_UPPERINPUT = 0, parameter [1:0] TOPADDSUB_CARRYSELECT = 0,
    parameter [1:0] BOTOUTPUT_SELECT = 0, parameter [1:0] BOTADDSUB_LOWERINPUT = 0,
    parameter [0:0] BOTADDSUB_UPPERINPUT = 0, parameter [1:0] BOTADDSUB_CARRYSELECT = 0,
    parameter [0:0] MODE_8x8 = 0, parameter [0:0] A_SIGNED = 0, parameter [0:0] B_SIGNED = 0
) (
    input CLK, CE,
    input [15:0] C, A, B, D,
    input AHOLD, BHOLD, CHOLD, DHOLD,
    input IRSTTOP, IRSTBOT, ORSTTOP, ORSTBOT,
    input OLOADTOP, OLOADBOT, ADDSUBTOP, ADDSUBBOT,
    input OHOLDTOP, OHOLDBOT,
    input CI, ACCUMCI, SIGNEXTIN,
    output [31:0] O,
    output CO, ACCUMCO, SIGNEXTOUT);
    SB_MAC16 #(
        .NEG_TRIGGER(NEG_TRIGGER), .C_REG(C_REG), .A_REG(A_REG), .B_REG(B_REG), .D_REG(D_REG),
        .TOP_8x8_MULT_REG(TOP_8x8_MULT_REG), .BOT_8x8_MULT_REG(BOT_8x8_MULT_REG),
        .PIPELINE_16x16_MULT_REG1(PIPELINE_16x16_MULT_REG1), .PIPELINE_16x16_MULT_REG2(PIPELINE_16x16_MULT_REG2),
        .TOPOUTPUT_SELECT(TOPOUTPUT_SELECT), .TOPADDSUB_LOWERINPUT(TOPADDSUB_LOWERINPUT),
        .TOPADDSUB_UPPERINPUT(TOPADDSUB_UPPERINPUT), .TOPADDSUB_CARRYSELECT(TOPADDSUB_CARRYSELECT),
        .BOTOUTPUT_SELECT(BOTOUTPUT_SELECT), .BOTADDSUB_LOWERINPUT(BOTADDSUB_LOWERINPUT),
        .BOTADDSUB_UPPERINPUT(BOTADDSUB_UPPERINPUT), .BOTADDSUB_CARRYSELECT(BOTADDSUB_CARRYSELECT),
        .MODE_8x8(MODE_8x8), .A_SIGNED(A_SIGNED), .B_SIGNED(B_SIGNED)
    ) m (
        .CLK(CLK), .CE(CE), .C(C), .A(A), .B(B), .D(D),
        .AHOLD(AHOLD), .BHOLD(BHOLD), .CHOLD(CHOLD), .DHOLD(DHOLD),
        .IRSTTOP(IRSTTOP), .IRSTBOT(IRSTBOT), .ORSTTOP(ORSTTOP), .ORSTBOT(ORSTBOT),
        .OLOADTOP(OLOADTOP), .OLOADBOT(OLOADBOT), .ADDSUBTOP(ADDSUBTOP), .ADDSUBBOT(ADDSUBBOT),
        .OHOLDTOP(OHOLDTOP), .OHOLDBOT(OHOLDBOT), .CI(CI), .ACCUMCI(ACCUMCI), .SIGNEXTIN(SIGNEXTIN),
        .O(O), .CO(CO), .ACCUMCO(ACCUMCO), .SIGNEXTOUT(SIGNEXTOUT));
endmodule

// PDP4K (Radiant iCE40UP EBR, 4 Kbit pseudo dual port) = SB_RAM40_4K.
// MASK_N: 1 = bit not written (the IP drives it with ~byte_enable), same as SB_RAM40_4K.MASK.
module PDP4K #(
    parameter DATA_WIDTH_W = "16",
    parameter DATA_WIDTH_R = "16",
    parameter INITVAL_0 = "0x0000000000000000000000000000000000000000000000000000000000000000",
    parameter INITVAL_1 = "0x0000000000000000000000000000000000000000000000000000000000000000",
    parameter INITVAL_2 = "0x0000000000000000000000000000000000000000000000000000000000000000",
    parameter INITVAL_3 = "0x0000000000000000000000000000000000000000000000000000000000000000",
    parameter INITVAL_4 = "0x0000000000000000000000000000000000000000000000000000000000000000",
    parameter INITVAL_5 = "0x0000000000000000000000000000000000000000000000000000000000000000",
    parameter INITVAL_6 = "0x0000000000000000000000000000000000000000000000000000000000000000",
    parameter INITVAL_7 = "0x0000000000000000000000000000000000000000000000000000000000000000",
    parameter INITVAL_8 = "0x0000000000000000000000000000000000000000000000000000000000000000",
    parameter INITVAL_9 = "0x0000000000000000000000000000000000000000000000000000000000000000",
    parameter INITVAL_A = "0x0000000000000000000000000000000000000000000000000000000000000000",
    parameter INITVAL_B = "0x0000000000000000000000000000000000000000000000000000000000000000",
    parameter INITVAL_C = "0x0000000000000000000000000000000000000000000000000000000000000000",
    parameter INITVAL_D = "0x0000000000000000000000000000000000000000000000000000000000000000",
    parameter INITVAL_E = "0x0000000000000000000000000000000000000000000000000000000000000000",
    parameter INITVAL_F = "0x0000000000000000000000000000000000000000000000000000000000000000"
) (
    input  wire [10:0] ADR, ADW,
    input  wire [15:0] DI, MASK_N,
    input  wire        CER, CKR, RE, CEW, CKW, WE,
    output wire [15:0] DO);

    function [255:0] h2b(input [66*8-1:0] s);
        integer i; reg [7:0] c;
        begin
            h2b = 0;
            for (i = 0; i < 64; i = i + 1) begin
                c = s[i*8 +: 8];
                h2b[i*4 +: 4] = (c >= "0" && c <= "9") ? c - "0" :
                                (c >= "a" && c <= "f") ? c - "a" + 10 :
                                (c >= "A" && c <= "F") ? c - "A" + 10 : 4'd0;
            end
        end
    endfunction
    function integer wmode(input [2*8-1:0] s);
        wmode = (s == "16") ? 0 : (s == " 8" || s == "8") ? 1 : (s == " 4" || s == "4") ? 2 : 3;
    endfunction

    SB_RAM40_4K #(
        .READ_MODE(wmode(DATA_WIDTH_R)), .WRITE_MODE(wmode(DATA_WIDTH_W)),
        .INIT_0(h2b(INITVAL_0)), .INIT_1(h2b(INITVAL_1)), .INIT_2(h2b(INITVAL_2)), .INIT_3(h2b(INITVAL_3)),
        .INIT_4(h2b(INITVAL_4)), .INIT_5(h2b(INITVAL_5)), .INIT_6(h2b(INITVAL_6)), .INIT_7(h2b(INITVAL_7)),
        .INIT_8(h2b(INITVAL_8)), .INIT_9(h2b(INITVAL_9)), .INIT_A(h2b(INITVAL_A)), .INIT_B(h2b(INITVAL_B)),
        .INIT_C(h2b(INITVAL_C)), .INIT_D(h2b(INITVAL_D)), .INIT_E(h2b(INITVAL_E)), .INIT_F(h2b(INITVAL_F))
    ) m (
        .RDATA(DO), .RCLK(CKR), .RCLKE(CER), .RE(RE), .RADDR(ADR),
        .WCLK(CKW), .WCLKE(CEW), .WE(WE), .WADDR(ADW), .MASK(MASK_N), .WDATA(DI));
endmodule

// iCE40 WARMBOOT (FPGA reconfiguration): no simulation behaviour.
module WARMBOOT (input wire S1, input wire S0, input wire BOOT);
endmodule

// PDP16K (Lattice Nexus EBR): appears only in the IP's unused LIFCL generate branch.
// Empty stub so the reference elaborates; never instantiated for FAMILY "iCE40UP".
module PDP16K #(
    parameter ASYNC_RST_RELEASE = "0",
    parameter CSDECODE_R = "0",
    parameter CSDECODE_W = "0",
    parameter DATA_WIDTH_R = "0",
    parameter DATA_WIDTH_W = "0",
    parameter ECC = "0",
    parameter INIT_DATA = "0",
    parameter OUTREG = "0",
    parameter RESETMODE = "0",
    parameter INITVAL_00 = "0",
    parameter INITVAL_01 = "0",
    parameter INITVAL_02 = "0",
    parameter INITVAL_03 = "0",
    parameter INITVAL_04 = "0",
    parameter INITVAL_05 = "0",
    parameter INITVAL_06 = "0",
    parameter INITVAL_07 = "0",
    parameter INITVAL_08 = "0",
    parameter INITVAL_09 = "0",
    parameter INITVAL_0A = "0",
    parameter INITVAL_0B = "0",
    parameter INITVAL_0C = "0",
    parameter INITVAL_0D = "0",
    parameter INITVAL_0E = "0",
    parameter INITVAL_0F = "0",
    parameter INITVAL_10 = "0",
    parameter INITVAL_11 = "0",
    parameter INITVAL_12 = "0",
    parameter INITVAL_13 = "0",
    parameter INITVAL_14 = "0",
    parameter INITVAL_15 = "0",
    parameter INITVAL_16 = "0",
    parameter INITVAL_17 = "0",
    parameter INITVAL_18 = "0",
    parameter INITVAL_19 = "0",
    parameter INITVAL_1A = "0",
    parameter INITVAL_1B = "0",
    parameter INITVAL_1C = "0",
    parameter INITVAL_1D = "0",
    parameter INITVAL_1E = "0",
    parameter INITVAL_1F = "0",
    parameter INITVAL_20 = "0",
    parameter INITVAL_21 = "0",
    parameter INITVAL_22 = "0",
    parameter INITVAL_23 = "0",
    parameter INITVAL_24 = "0",
    parameter INITVAL_25 = "0",
    parameter INITVAL_26 = "0",
    parameter INITVAL_27 = "0",
    parameter INITVAL_28 = "0",
    parameter INITVAL_29 = "0",
    parameter INITVAL_2A = "0",
    parameter INITVAL_2B = "0",
    parameter INITVAL_2C = "0",
    parameter INITVAL_2D = "0",
    parameter INITVAL_2E = "0",
    parameter INITVAL_2F = "0",
    parameter INITVAL_30 = "0",
    parameter INITVAL_31 = "0",
    parameter INITVAL_32 = "0",
    parameter INITVAL_33 = "0",
    parameter INITVAL_34 = "0",
    parameter INITVAL_35 = "0",
    parameter INITVAL_36 = "0",
    parameter INITVAL_37 = "0",
    parameter INITVAL_38 = "0",
    parameter INITVAL_39 = "0",
    parameter INITVAL_3A = "0",
    parameter INITVAL_3B = "0",
    parameter INITVAL_3C = "0",
    parameter INITVAL_3D = "0",
    parameter INITVAL_3E = "0",
    parameter INITVAL_3F = "0"
) (input [13:0] ADR, ADW, input [35:0] DI, input [2:0] CSR, CSW, input CER, CEW, CLKR, CLKW, RST,
   output [35:0] DO, output ONEBITERR, TWOBITERR);
endmodule
