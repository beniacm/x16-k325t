-- hdmi_out_m1.vhdl (x16-k325t): vga_to_hdmi + the fabric 10:1 serialisers for J11 (Sipeed DVI
-- Pmod), as in the MEGA65 K325T top: green and clock pairs are swapped on the board, so their
-- symbols are inverted.  640x480p (CEA VIC 1, 4:3) at the 25.000 MHz VERA pixel clock, negative
-- syncs; 48 kHz L-PCM with ACR N = 6144, CTS = 25000 (fs = 25 MHz * N / (128 * CTS) = 48 kHz).
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.types_pkg.all;

entity hdmi_out_m1 is
  port (
    clk25       : in  std_logic;
    clk250      : in  std_logic;
    rst         : in  std_logic;                       -- clk25
    vga_r       : in  std_logic_vector(7 downto 0);
    vga_g       : in  std_logic_vector(7 downto 0);
    vga_b       : in  std_logic_vector(7 downto 0);
    vga_hs      : in  std_logic;                       -- active high
    vga_vs      : in  std_logic;                       -- active high
    vga_de      : in  std_logic;
    pcm_clken   : in  std_logic;                       -- 48 kHz, in clk25
    pcm_l       : in  std_logic_vector(15 downto 0);
    pcm_r       : in  std_logic_vector(15 downto 0);
    pcm_acr     : in  std_logic;                       -- 1 kHz, in clk25
    tmds_data_p : out std_logic_vector(2 downto 0);
    tmds_data_n : out std_logic_vector(2 downto 0);
    tmds_clk_p  : out std_logic;
    tmds_clk_n  : out std_logic
  );
end entity;

architecture rtl of hdmi_out_m1 is
  signal tmds     : slv_9_0_t(0 to 2);
  signal tmds_pin : slv_9_0_t(0 to 2);
begin
  hdmi0 : entity work.vga_to_hdmi
    port map (
      select_44100 => '0',
      dvi     => '0',
      vic     => std_logic_vector(to_unsigned(1, 8)),   -- 640x480p59.94/60 (here 59.52 Hz)
      aspect  => "01",                                  -- 4:3
      pix_rep => '0',
      vs_pol  => '0',
      hs_pol  => '0',
      vga_rst => rst,
      vga_clk => clk25,
      vga_vs  => vga_vs,
      vga_hs  => vga_hs,
      vga_de  => vga_de,
      vga_r   => vga_r,
      vga_g   => vga_g,
      vga_b   => vga_b,
      pcm_rst   => rst,
      pcm_clk   => clk25,
      pcm_clken => pcm_clken,
      pcm_l     => pcm_l,
      pcm_r     => pcm_r,
      pcm_acr   => pcm_acr,
      pcm_n     => std_logic_vector(to_unsigned(6144, 20)),
      pcm_cts   => std_logic_vector(to_unsigned(25000, 20)),
      tmds      => tmds
    );

  tmds_pin(0) <= tmds(0);
  tmds_pin(1) <= not tmds(1);
  tmds_pin(2) <= tmds(2);

  HDMI_CLK : entity work.serialiser_10to1_selectio
    port map (clk_x10 => clk250, d => "1111100000",      -- inverted "0000011111"
              out_u_p => open, out_u_n => open, out_p => tmds_clk_p, out_n => tmds_clk_n);

  GEN_HDMI_DATA : for i in 0 to 2 generate
    HDMI_DATA : entity work.serialiser_10to1_selectio
      port map (clk_x10 => clk250, d => tmds_pin(i),
                out_u_p => open, out_u_n => open, out_p => tmds_data_p(i), out_n => tmds_data_n(i));
  end generate;
end architecture;
