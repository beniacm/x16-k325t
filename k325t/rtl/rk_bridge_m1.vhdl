-- rk_bridge_m1.vhdl (x16-k325t): rk_bridge with only the ports this core uses, as plain
-- std_logic_vector (instantiated from Verilog; also converted to Verilog by GHDL for the
-- Verilator simulation).  Unused bridge functions are tied idle:
--   SD emulator: no read / write request, card not initialised (m65io serves nothing)
--   monitor UART: line idle (no output), matrix / joysticks / pots / Ethernet / VIDEO unused
--   configuration flash pass-through (0x50): its pins are NOT connected in this core, so the
--   module cannot read or write the flash through this bitstream
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity rk_bridge_m1 is
  generic (
    CORE_ID  : std_logic_vector(7 downto 0) := x"05";
    BIT_CLKS : integer := 79
  );
  port (
    clk          : in  std_logic;                       -- fast bridge clock (160 MHz)
    cpuclk       : in  std_logic;                       -- core side (clk16)
    spi_sck      : in  std_logic;
    spi_cs_n     : in  std_logic;
    spi_mosi     : in  std_logic;
    spi_miso     : out std_logic;
    ctrl         : out std_logic_vector(7 downto 0);    -- INPUT ctrl, in cpuclk
    video_diag   : in  std_logic_vector(31 downto 0);   -- STATUS 60..63
    video_diag2  : in  std_logic_vector(63 downto 0);   -- STATUS 64..71
    iprog_toggle : out std_logic;                       -- 0x60 IPROG (clk domain)
    iprog_addr   : out std_logic_vector(31 downto 0);
    spi_active   : out std_logic
  );
end entity;

architecture rtl of rk_bridge_m1 is
begin
  bridge : entity work.rk_bridge
    generic map (BIT_CLKS => BIT_CLKS, CORE_ID => CORE_ID)
    port map (
      clk => clk, cpuclk => cpuclk,
      spi_sck => spi_sck, spi_cs_n => spi_cs_n, spi_mosi => spi_mosi, spi_miso => spi_miso,
      sd_rd_req => '0', sd_wr_req => '0', sd_lba => (others => '0'), sd_seq => (others => '0'),
      sd_inited => '0', sd_cmd_cnt => (others => '0'), sd_last_cmd => (others => '0'),
      sd_rd_ready => open, sd_rd_error => open, sd_wr_ack => open,
      rbuf_addr => (others => '0'), rbuf_data => open,
      wbuf_we => '0', wbuf_addr => (others => '0'), wbuf_data => (others => '0'),
      mon_rx => open, mon_tx => '1',
      matrix_col_idx => 0, matrix_col => open,
      joya => open, joyb => open, ctrl => ctrl, pots => open,
      flash_active => open, flash_sck => open, flash_cs_n => open, flash_mosi => open,
      flash_miso => '1',
      iprog_toggle => iprog_toggle, video_sel => open,
      video_diag => video_diag, video_diag2 => video_diag2,
      sd_status => (others => '0'), sd_diag => (others => '0'),
      iprog_addr => iprog_addr,
      eth_tx_avail => '0', eth_tx_len => (others => '0'), eth_tx_raddr => open,
      eth_tx_rdata => (others => '0'), eth_tx_pop => open, eth_tx_drops => (others => '0'),
      eth_rx_free => (others => '0'), eth_rx_we => open, eth_rx_waddr => open,
      eth_rx_wdata => open, eth_rx_push => open, eth_rx_len => open,
      spi_active => spi_active
    );
end architecture;
