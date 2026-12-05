-- sd_emu_x16.vhdl (x16-k325t): sd_emu with SYNC_IN = true and plain vector ports, for VERA's SPI
-- master (clk25, 12.5 MHz / 390 kHz SCLK) with the emulator at 100 MHz (>= 8x SCLK).
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity sd_emu_x16 is
  port (
    clk       : in  std_logic;
    sd_cs_n   : in  std_logic;
    sd_sclk   : in  std_logic;
    sd_mosi   : in  std_logic;
    sd_miso   : out std_logic;
    rd_req    : out std_logic;
    wr_req    : out std_logic;
    req_lba   : out std_logic_vector(31 downto 0);
    req_seq   : out std_logic_vector(7 downto 0);
    rd_ready  : in  std_logic;
    rd_error  : in  std_logic;
    wr_ack    : in  std_logic;
    wr_nak    : in  std_logic;            -- the server refused the write block
    abort     : in  std_logic;            -- machine reset (level, any clock)
    rbuf_addr : out std_logic_vector(8 downto 0);
    rbuf_data : in  std_logic_vector(7 downto 0);
    wbuf_we   : out std_logic;
    wbuf_addr : out std_logic_vector(8 downto 0);
    wbuf_data : out std_logic_vector(7 downto 0);
    inited    : out std_logic;
    cmd_count : out std_logic_vector(7 downto 0);
    last_cmd  : out std_logic_vector(7 downto 0)
  );
end entity;

architecture rtl of sd_emu_x16 is
  signal lba_u : unsigned(31 downto 0);
  signal seq_u, cc_u, lc_u : unsigned(7 downto 0);
  signal ra_u, wa_u : unsigned(8 downto 0);
begin
  req_lba <= std_logic_vector(lba_u); req_seq <= std_logic_vector(seq_u);
  cmd_count <= std_logic_vector(cc_u); last_cmd <= std_logic_vector(lc_u);
  rbuf_addr <= std_logic_vector(ra_u); wbuf_addr <= std_logic_vector(wa_u);
  emu : entity work.sd_emu
    generic map (SYNC_IN => true)
    port map (
      clk => clk, sd_cs_n => sd_cs_n, sd_sclk => sd_sclk, sd_mosi => sd_mosi, sd_miso => sd_miso,
      rd_req => rd_req, wr_req => wr_req, req_lba => lba_u, req_seq => seq_u,
      rd_ready => rd_ready, rd_error => rd_error, wr_ack => wr_ack, wr_nak => wr_nak, abort => abort,
      rbuf_addr => ra_u, rbuf_data => rbuf_data,
      wbuf_we => wbuf_we, wbuf_addr => wa_u, wbuf_data => wbuf_data,
      inited => inited, cmd_count => cc_u, last_cmd => lc_u);
end architecture;
