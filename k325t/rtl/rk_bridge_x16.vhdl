-- rk_bridge_x16.vhdl (x16-k325t): rk_bridge for the X16 machine, plain std_logic_vector ports.
--   SD emulator interface (cpuclk = the SD emulator's clock), INPUT ctrl, IPROG, STATUS 60..71
--   diagnostics and the CORE_PUT mailbox (command 0x90).  Monitor UART, matrix, joysticks, pots,
--   and Ethernet are idle.  The configuration-flash pass-through (0x50, x1 SPI) goes to the flash pins
--   through the top's STARTUPE2 (flash_*), as in the MEGA65 core.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity rk_bridge_x16 is
  generic (
    CORE_ID  : std_logic_vector(7 downto 0) := x"05";
    BIT_CLKS : integer := 79
  );
  port (
    clk          : in  std_logic;                       -- bridge clock (162.5 MHz from top 3)
    cpuclk       : in  std_logic;                       -- SD emulator clock (100 MHz)
    spi_sck      : in  std_logic;
    spi_cs_n     : in  std_logic;
    spi_mosi     : in  std_logic;
    spi_miso     : out std_logic;
    -- SD emulator (cpuclk)
    sd_rd_req    : in  std_logic;
    sd_wr_req    : in  std_logic;
    sd_lba       : in  std_logic_vector(31 downto 0);
    sd_seq       : in  std_logic_vector(7 downto 0);
    sd_inited    : in  std_logic;
    sd_cmd_cnt   : in  std_logic_vector(7 downto 0);
    sd_last_cmd  : in  std_logic_vector(7 downto 0);
    sd_rd_ready  : out std_logic;
    sd_rd_error  : out std_logic;
    sd_wr_ack    : out std_logic;
    sd_wr_nak    : out std_logic;
    rbuf_addr    : in  std_logic_vector(8 downto 0);
    rbuf_data    : out std_logic_vector(7 downto 0);
    wbuf_we      : in  std_logic;
    wbuf_addr    : in  std_logic_vector(8 downto 0);
    wbuf_data    : in  std_logic_vector(7 downto 0);
    -- INPUT ctrl (cpuclk), diagnostics, IPROG
    ctrl         : out std_logic_vector(7 downto 0);
    video_diag   : in  std_logic_vector(31 downto 0);   -- STATUS 60..63
    video_diag2  : in  std_logic_vector(63 downto 0);   -- STATUS 64..71
    core_stat    : in  std_logic_vector(639 downto 0);  -- STATUS 72..151
    core_stat2   : in  std_logic_vector(543 downto 0);  -- STATUS 152..219 (RAM peek)
    caps         : in  std_logic_vector(7 downto 0);    -- STATUS 51 core capabilities (constant)
    video_sel    : out std_logic_vector(7 downto 0);    -- 0x70 VIDEO (clk domain; static levels)
    iprog_toggle : out std_logic;
    iprog_addr   : out std_logic_vector(31 downto 0);
    -- configuration flash pass-through (clk; SPI mode 0, x1)
    flash_active : out std_logic;
    flash_sck    : out std_logic;
    flash_cs_n   : out std_logic;
    flash_mosi   : out std_logic;
    flash_miso   : in  std_logic;
    -- CORE_PUT mailbox (clk)
    core_rx_free : in  std_logic_vector(3 downto 0);
    core_rx_we   : out std_logic;
    core_rx_waddr: out std_logic_vector(10 downto 0);
    core_rx_wdata: out std_logic_vector(7 downto 0);
    core_rx_push : out std_logic;
    core_rx_len  : out std_logic_vector(10 downto 0);
    spi_active   : out std_logic
  );
end entity;

architecture rtl of rk_bridge_x16 is
  signal waddr_u, len_u : unsigned(10 downto 0);
begin
  core_rx_waddr <= std_logic_vector(waddr_u);
  core_rx_len   <= std_logic_vector(len_u);

  bridge : entity work.rk_bridge
    generic map (BIT_CLKS => BIT_CLKS, CORE_ID => CORE_ID, CORE_PUT => true)
    port map (
      clk => clk, cpuclk => cpuclk,
      spi_sck => spi_sck, spi_cs_n => spi_cs_n, spi_mosi => spi_mosi, spi_miso => spi_miso,
      sd_rd_req => sd_rd_req, sd_wr_req => sd_wr_req, sd_lba => unsigned(sd_lba),
      sd_seq => unsigned(sd_seq), sd_inited => sd_inited, sd_cmd_cnt => unsigned(sd_cmd_cnt),
      sd_last_cmd => unsigned(sd_last_cmd),
      sd_rd_ready => sd_rd_ready, sd_rd_error => sd_rd_error, sd_wr_ack => sd_wr_ack, sd_wr_nak => sd_wr_nak,
      rbuf_addr => unsigned(rbuf_addr), rbuf_data => rbuf_data,
      wbuf_we => wbuf_we, wbuf_addr => unsigned(wbuf_addr), wbuf_data => wbuf_data,
      mon_rx => open, mon_tx => '1',
      matrix_col_idx => 0, matrix_col => open,
      joya => open, joyb => open, ctrl => ctrl, pots => open,
      flash_active => flash_active, flash_sck => flash_sck, flash_cs_n => flash_cs_n,
      flash_mosi => flash_mosi, flash_miso => flash_miso,
      iprog_toggle => iprog_toggle, video_sel => video_sel,
      video_diag => video_diag, video_diag2 => video_diag2, core_stat => core_stat, core_stat2 => core_stat2, caps => caps,
      sd_status => (others => '0'), sd_diag => (others => '0'),
      iprog_addr => iprog_addr,
      eth_tx_avail => '0', eth_tx_len => (others => '0'), eth_tx_raddr => open,
      eth_tx_rdata => (others => '0'), eth_tx_pop => open, eth_tx_drops => (others => '0'),
      eth_rx_free => (others => '0'), eth_rx_we => open, eth_rx_waddr => open,
      eth_rx_wdata => open, eth_rx_push => open, eth_rx_len => open,
      core_rx_free => unsigned(core_rx_free), core_rx_we => core_rx_we, core_rx_waddr => waddr_u,
      core_rx_wdata => core_rx_wdata, core_rx_push => core_rx_push, core_rx_len => len_u,
      spi_active => spi_active
    );
end architecture;
