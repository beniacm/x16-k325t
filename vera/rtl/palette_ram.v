//`default_nettype none
// Port (x16-k325t): replaces the Lattice Radiant IP 'palette_ram' (256 x 16 EBR, pseudo dual
// port, byte enables, REGMODE noreg = one clock read latency, initialised from
// palette_ram.mem).  Generic Verilog: Vivado infers block RAM (or LUT RAM) with byte write
// enables.  Read during write of the same address returns the old value, as the iCE40 EBR
// model does.  The power-up contents below are palette_ram.mem (= the IP's INIT_VALUE_00..0F).

module palette_ram(
    input  wire        wr_clk_i,
    input  wire        rd_clk_i,
    input  wire        rst_i,
    input  wire        wr_clk_en_i,
    input  wire        rd_en_i,
    input  wire        rd_clk_en_i,
    input  wire        wr_en_i,
    input  wire  [1:0] ben_i,
    input  wire [15:0] wr_data_i,
    input  wire  [7:0] wr_addr_i,
    input  wire  [7:0] rd_addr_i,
    output reg  [15:0] rd_data_o);

    reg [15:0] mem [0:255];

    always @(posedge wr_clk_i) begin
        if (wr_en_i && wr_clk_en_i) begin
            if (ben_i[1]) mem[wr_addr_i][15:8] <= wr_data_i[15:8];
            if (ben_i[0]) mem[wr_addr_i][7:0]  <= wr_data_i[7:0];
        end
    end

    always @(posedge rd_clk_i) begin
        if (rd_en_i && rd_clk_en_i)
            rd_data_o <= mem[rd_addr_i];
    end

    initial begin
        rd_data_o = 16'h0000;
        mem[  0] = 16'h0000;
        mem[  1] = 16'h0FFF;
        mem[  2] = 16'h0800;
        mem[  3] = 16'h0AFE;
        mem[  4] = 16'h0C4C;
        mem[  5] = 16'h00C5;
        mem[  6] = 16'h000A;
        mem[  7] = 16'h0EE7;
        mem[  8] = 16'h0D85;
        mem[  9] = 16'h0640;
        mem[ 10] = 16'h0F77;
        mem[ 11] = 16'h0333;
        mem[ 12] = 16'h0777;
        mem[ 13] = 16'h0AF6;
        mem[ 14] = 16'h008F;
        mem[ 15] = 16'h0BBB;
        mem[ 16] = 16'h0000;
        mem[ 17] = 16'h0111;
        mem[ 18] = 16'h0222;
        mem[ 19] = 16'h0333;
        mem[ 20] = 16'h0444;
        mem[ 21] = 16'h0555;
        mem[ 22] = 16'h0666;
        mem[ 23] = 16'h0777;
        mem[ 24] = 16'h0888;
        mem[ 25] = 16'h0999;
        mem[ 26] = 16'h0AAA;
        mem[ 27] = 16'h0BBB;
        mem[ 28] = 16'h0CCC;
        mem[ 29] = 16'h0DDD;
        mem[ 30] = 16'h0EEE;
        mem[ 31] = 16'h0FFF;
        mem[ 32] = 16'h0211;
        mem[ 33] = 16'h0433;
        mem[ 34] = 16'h0644;
        mem[ 35] = 16'h0866;
        mem[ 36] = 16'h0A88;
        mem[ 37] = 16'h0C99;
        mem[ 38] = 16'h0FBB;
        mem[ 39] = 16'h0211;
        mem[ 40] = 16'h0422;
        mem[ 41] = 16'h0633;
        mem[ 42] = 16'h0844;
        mem[ 43] = 16'h0A55;
        mem[ 44] = 16'h0C66;
        mem[ 45] = 16'h0F77;
        mem[ 46] = 16'h0200;
        mem[ 47] = 16'h0411;
        mem[ 48] = 16'h0611;
        mem[ 49] = 16'h0822;
        mem[ 50] = 16'h0A22;
        mem[ 51] = 16'h0C33;
        mem[ 52] = 16'h0F33;
        mem[ 53] = 16'h0200;
        mem[ 54] = 16'h0400;
        mem[ 55] = 16'h0600;
        mem[ 56] = 16'h0800;
        mem[ 57] = 16'h0A00;
        mem[ 58] = 16'h0C00;
        mem[ 59] = 16'h0F00;
        mem[ 60] = 16'h0221;
        mem[ 61] = 16'h0443;
        mem[ 62] = 16'h0664;
        mem[ 63] = 16'h0886;
        mem[ 64] = 16'h0AA8;
        mem[ 65] = 16'h0CC9;
        mem[ 66] = 16'h0FEB;
        mem[ 67] = 16'h0211;
        mem[ 68] = 16'h0432;
        mem[ 69] = 16'h0653;
        mem[ 70] = 16'h0874;
        mem[ 71] = 16'h0A95;
        mem[ 72] = 16'h0CB6;
        mem[ 73] = 16'h0FD7;
        mem[ 74] = 16'h0210;
        mem[ 75] = 16'h0431;
        mem[ 76] = 16'h0651;
        mem[ 77] = 16'h0862;
        mem[ 78] = 16'h0A82;
        mem[ 79] = 16'h0CA3;
        mem[ 80] = 16'h0FC3;
        mem[ 81] = 16'h0210;
        mem[ 82] = 16'h0430;
        mem[ 83] = 16'h0640;
        mem[ 84] = 16'h0860;
        mem[ 85] = 16'h0A80;
        mem[ 86] = 16'h0C90;
        mem[ 87] = 16'h0FB0;
        mem[ 88] = 16'h0121;
        mem[ 89] = 16'h0343;
        mem[ 90] = 16'h0564;
        mem[ 91] = 16'h0786;
        mem[ 92] = 16'h09A8;
        mem[ 93] = 16'h0BC9;
        mem[ 94] = 16'h0DFB;
        mem[ 95] = 16'h0121;
        mem[ 96] = 16'h0342;
        mem[ 97] = 16'h0463;
        mem[ 98] = 16'h0684;
        mem[ 99] = 16'h08A5;
        mem[100] = 16'h09C6;
        mem[101] = 16'h0BF7;
        mem[102] = 16'h0120;
        mem[103] = 16'h0241;
        mem[104] = 16'h0461;
        mem[105] = 16'h0582;
        mem[106] = 16'h06A2;
        mem[107] = 16'h08C3;
        mem[108] = 16'h09F3;
        mem[109] = 16'h0120;
        mem[110] = 16'h0240;
        mem[111] = 16'h0360;
        mem[112] = 16'h0480;
        mem[113] = 16'h05A0;
        mem[114] = 16'h06C0;
        mem[115] = 16'h07F0;
        mem[116] = 16'h0121;
        mem[117] = 16'h0343;
        mem[118] = 16'h0465;
        mem[119] = 16'h0686;
        mem[120] = 16'h08A8;
        mem[121] = 16'h09CA;
        mem[122] = 16'h0BFC;
        mem[123] = 16'h0121;
        mem[124] = 16'h0242;
        mem[125] = 16'h0364;
        mem[126] = 16'h0485;
        mem[127] = 16'h05A6;
        mem[128] = 16'h06C8;
        mem[129] = 16'h07F9;
        mem[130] = 16'h0020;
        mem[131] = 16'h0141;
        mem[132] = 16'h0162;
        mem[133] = 16'h0283;
        mem[134] = 16'h02A4;
        mem[135] = 16'h03C5;
        mem[136] = 16'h03F6;
        mem[137] = 16'h0020;
        mem[138] = 16'h0041;
        mem[139] = 16'h0061;
        mem[140] = 16'h0082;
        mem[141] = 16'h00A2;
        mem[142] = 16'h00C3;
        mem[143] = 16'h00F3;
        mem[144] = 16'h0122;
        mem[145] = 16'h0344;
        mem[146] = 16'h0466;
        mem[147] = 16'h0688;
        mem[148] = 16'h08AA;
        mem[149] = 16'h09CC;
        mem[150] = 16'h0BFF;
        mem[151] = 16'h0122;
        mem[152] = 16'h0244;
        mem[153] = 16'h0366;
        mem[154] = 16'h0488;
        mem[155] = 16'h05AA;
        mem[156] = 16'h06CC;
        mem[157] = 16'h07FF;
        mem[158] = 16'h0022;
        mem[159] = 16'h0144;
        mem[160] = 16'h0166;
        mem[161] = 16'h0288;
        mem[162] = 16'h02AA;
        mem[163] = 16'h03CC;
        mem[164] = 16'h03FF;
        mem[165] = 16'h0022;
        mem[166] = 16'h0044;
        mem[167] = 16'h0066;
        mem[168] = 16'h0088;
        mem[169] = 16'h00AA;
        mem[170] = 16'h00CC;
        mem[171] = 16'h00FF;
        mem[172] = 16'h0112;
        mem[173] = 16'h0334;
        mem[174] = 16'h0456;
        mem[175] = 16'h0668;
        mem[176] = 16'h088A;
        mem[177] = 16'h09AC;
        mem[178] = 16'h0BCF;
        mem[179] = 16'h0112;
        mem[180] = 16'h0224;
        mem[181] = 16'h0346;
        mem[182] = 16'h0458;
        mem[183] = 16'h056A;
        mem[184] = 16'h068C;
        mem[185] = 16'h079F;
        mem[186] = 16'h0002;
        mem[187] = 16'h0114;
        mem[188] = 16'h0126;
        mem[189] = 16'h0238;
        mem[190] = 16'h024A;
        mem[191] = 16'h035C;
        mem[192] = 16'h036F;
        mem[193] = 16'h0002;
        mem[194] = 16'h0014;
        mem[195] = 16'h0016;
        mem[196] = 16'h0028;
        mem[197] = 16'h002A;
        mem[198] = 16'h003C;
        mem[199] = 16'h003F;
        mem[200] = 16'h0112;
        mem[201] = 16'h0334;
        mem[202] = 16'h0546;
        mem[203] = 16'h0768;
        mem[204] = 16'h098A;
        mem[205] = 16'h0B9C;
        mem[206] = 16'h0DBF;
        mem[207] = 16'h0112;
        mem[208] = 16'h0324;
        mem[209] = 16'h0436;
        mem[210] = 16'h0648;
        mem[211] = 16'h085A;
        mem[212] = 16'h096C;
        mem[213] = 16'h0B7F;
        mem[214] = 16'h0102;
        mem[215] = 16'h0214;
        mem[216] = 16'h0416;
        mem[217] = 16'h0528;
        mem[218] = 16'h062A;
        mem[219] = 16'h083C;
        mem[220] = 16'h093F;
        mem[221] = 16'h0102;
        mem[222] = 16'h0204;
        mem[223] = 16'h0306;
        mem[224] = 16'h0408;
        mem[225] = 16'h050A;
        mem[226] = 16'h060C;
        mem[227] = 16'h070F;
        mem[228] = 16'h0212;
        mem[229] = 16'h0434;
        mem[230] = 16'h0646;
        mem[231] = 16'h0868;
        mem[232] = 16'h0A8A;
        mem[233] = 16'h0C9C;
        mem[234] = 16'h0FBE;
        mem[235] = 16'h0211;
        mem[236] = 16'h0423;
        mem[237] = 16'h0635;
        mem[238] = 16'h0847;
        mem[239] = 16'h0A59;
        mem[240] = 16'h0C6B;
        mem[241] = 16'h0F7D;
        mem[242] = 16'h0201;
        mem[243] = 16'h0413;
        mem[244] = 16'h0615;
        mem[245] = 16'h0826;
        mem[246] = 16'h0A28;
        mem[247] = 16'h0C3A;
        mem[248] = 16'h0F3C;
        mem[249] = 16'h0201;
        mem[250] = 16'h0403;
        mem[251] = 16'h0604;
        mem[252] = 16'h0806;
        mem[253] = 16'h0A08;
        mem[254] = 16'h0C09;
        mem[255] = 16'h0F0B;
    end

endmodule
