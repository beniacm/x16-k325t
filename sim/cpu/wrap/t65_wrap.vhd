-- T65 (C64MEGA65 copy) in 65C02 mode ("01"); asynchronous-read bus (din sampled at the rising edge).
library ieee;
use ieee.std_logic_1164.all;
entity dut_wrap is
  port (clk, res_n, irq_n, nmi_n, rdy : in std_logic;
        addr : out std_logic_vector(15 downto 0); we : out std_logic;
        wdata : out std_logic_vector(7 downto 0); rdata : in std_logic_vector(7 downto 0);
        sync : out std_logic; noread : out std_logic);
end entity;
architecture w of dut_wrap is
  signal a24  : std_logic_vector(23 downto 0);
  signal rwn  : std_logic;
  signal dout, din : std_logic_vector(7 downto 0);
begin
  din <= dout when rwn = '0' else rdata;   -- as the T65 header requires
  cpu : entity work.T65
    port map (mode => "01", bcd_en => '1', res_n => res_n, enable => '1', clk => clk, rdy => rdy,
              abort_n => '1', irq_n => irq_n, nmi_n => nmi_n, so_n => '1', r_w_n => rwn, sync => sync,
              ef => open, mf => open, xf => open, ml_n => open, vp_n => open, vda => open, vpa => open,
              a => a24, din => din, dout => dout, regs => open, debug => open, nmi_ack => open);
  addr <= a24(15 downto 0);
  we <= not rwn;
  wdata <= dout;
  noread <= '0';
end architecture;
