-- tb_cpu.vhd: common GHDL test bench for 65C02 candidates.
-- One bench_cycle() call per CPU cycle (bench.c via VHPIDIRECT), made after the
-- falling clock edge when the core's outputs for the cycle are stable; the
-- returned read data and pin levels are applied at once and sampled by the
-- core at the next rising edge (= end of the cycle).
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity tb_cpu is
end entity;

architecture sim of tb_cpu is
  function bench_cycle(addr : integer; flags : integer) return integer;
  attribute foreign of bench_cycle : function is "VHPIDIRECT ./libbench.so bench_cycle";
  function bench_cycle(addr : integer; flags : integer) return integer is
  begin
    assert false report "VHPIDIRECT bench_cycle not bound" severity failure;
    return 0;
  end function;

  signal clk    : std_logic := '1';
  signal res_n  : std_logic := '0';
  signal irq_n  : std_logic := '1';
  signal nmi_n  : std_logic := '1';
  signal rdy    : std_logic := '1';
  signal addr   : std_logic_vector(15 downto 0);
  signal we     : std_logic;
  signal wdata  : std_logic_vector(7 downto 0);
  signal rdata  : std_logic_vector(7 downto 0) := x"00";
  signal sync   : std_logic;
  signal noread : std_logic;
begin
  dut : entity work.dut_wrap
    port map (clk => clk, res_n => res_n, irq_n => irq_n, nmi_n => nmi_n, rdy => rdy,
              addr => addr, we => we, wdata => wdata, rdata => rdata, sync => sync, noread => noread);

  p_main : process
    variable r, fl, ra : integer;
    variable nchg : integer := 0;
    variable rwe : std_logic;
    function b2i(s : std_logic) return integer is
    begin
      if s = '1' then return 1; else return 0; end if;
    end function;
  begin
    loop
      clk <= '1';
      wait for 5 ns;
      clk <= '0';
      wait for 1 ns;
      fl := b2i(we) + 2 * b2i(sync) + 256 * to_integer(unsigned(to_01(wdata))) + 65536 * b2i(noread);
      ra := to_integer(unsigned(to_01(addr))); rwe := we;
      r := bench_cycle(ra, fl);
      rdata <= std_logic_vector(to_unsigned(r mod 256, 8));
      res_n <= '1' when (r / 256) mod 2 = 1 else '0';
      irq_n <= '1' when (r / 512) mod 2 = 1 else '0';
      nmi_n <= '1' when (r / 1024) mod 2 = 1 else '0';
      rdy   <= '1' when (r / 2048) mod 2 = 1 else '0';
      wait for 1 ns;
      -- the core must not change its bus outputs in reaction to the read data of the same cycle
      if to_integer(unsigned(to_01(addr))) /= ra or we /= rwe then
        nchg := nchg + 1;
        if nchg <= 5 then
          report "BUS-CHANGED after read data was applied (address depends on data in the same cycle)" severity note;
        end if;
      end if;
      if (r / 4096) mod 2 = 1 then
        std.env.finish;
      end if;
      wait for 3 ns;
    end loop;
  end process;
end architecture;
