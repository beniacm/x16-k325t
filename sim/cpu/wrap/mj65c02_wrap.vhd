-- MJoergen/65c02: addr_o valid in the cycle, rd_data_i sampled at the rising edge (combinational-read RAM).
-- The core has no SYNC pin; SYNC is taken from the control unit's cycle counter (cnt = 0 = opcode fetch),
-- the same signal the core's own simulation debug module uses as sync_i.
library ieee;
use ieee.std_logic_1164.all;
entity dut_wrap is
  port (clk, res_n, irq_n, nmi_n, rdy : in std_logic;
        addr : out std_logic_vector(15 downto 0); we : out std_logic;
        wdata : out std_logic_vector(7 downto 0); rdata : in std_logic_vector(7 downto 0);
        sync : out std_logic; noread : out std_logic);
end entity;
architecture w of dut_wrap is
  signal rst, irq, nmi, wr, rd : std_logic;
begin
  rst <= not res_n; irq <= not irq_n; nmi <= not nmi_n;
  cpu : entity work.cpu_65c02
    generic map (G_SIM => false, G_VARIANT => "65C02")
    port map (clk_i => clk, rst_i => rst, ce_i => rdy, nmi_i => nmi, nmi_ack_o => open, irq_i => irq,
              addr_o => addr, wr_en_o => wr, wr_data_o => wdata, rd_en_o => rd, rd_data_i => rdata,
              ioport_in_i => x"00", ioport_out_o => open, ioport_dir_o => open, debug_o => open);
  we <= wr;
  b_sync : block
    alias cnt is << signal .tb_cpu.dut.cpu.i_control.cnt : std_logic_vector(2 downto 0) >>;
  begin
    sync <= '1' when cnt = "000" else '0';
  end block;
  noread <= '1' when wr = '0' and rd = '0' else '0';
end architecture;
