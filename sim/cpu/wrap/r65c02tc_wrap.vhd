-- R65C02_TC (Jens Gutschmidt): asynchronous-read bus, d_i sampled at the rising edge.
library ieee;
use ieee.std_logic_1164.all;
library r65c02_tc;
entity dut_wrap is
  port (clk, res_n, irq_n, nmi_n, rdy : in std_logic;
        addr : out std_logic_vector(15 downto 0); we : out std_logic;
        wdata : out std_logic_vector(7 downto 0); rdata : in std_logic_vector(7 downto 0);
        sync : out std_logic; noread : out std_logic);
end entity;
architecture w of dut_wrap is
  signal wr, rd : std_logic;
begin
  cpu : entity r65c02_tc.r65c02_tc
    port map (clk_clk_i => clk, d_i => rdata, irq_n_i => irq_n, nmi_n_i => nmi_n, rdy_i => rdy,
              rst_rst_n_i => res_n, so_n_i => '1', a_o => addr, d_o => wdata, rd_o => rd,
              sync_o => sync, wr_n_o => open, wr_o => wr);
  we <= wr;
  noread <= '1' when wr = '0' and rd = '0' else '0';
end architecture;
