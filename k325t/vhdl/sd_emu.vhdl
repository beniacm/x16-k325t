--------------------------------------------------------------------------------
-- sd_emu.vhdl -- SPI-mode SDHC card emulator for the MEGA65 SD controller.
--
-- Sits on the internal SD bus (cs_bo/sclk_o/mosi_o -> miso_i) in the SAME
-- clock domain as the controller (cpuclock).  It does not store data: every
-- CMD17 raises rd_req + lba, and the card answers 0xFF ("not ready yet") until
-- an external server (the Rockchip, via rk_bridge) has filled the read
-- buffer.  Writes (CMD24/CMD25) are captured into the write buffer, the card
-- signals busy until the server acknowledges with wr_ack.  The MEGA65
-- controller waits indefinitely for the data token / busy release, and HYPPO
-- allows ~0.4 s per operation, so on-demand serving is fine.
--
-- Timing model (see sdcard.vhdl): the controller toggles sclk_r every
-- (divider+1) clocks and samples miso / changes mosi on the clock edge that
-- ends the HIGH phase.  An "event" here is the first clock edge on which
-- sclk is seen high (sclk='1', sclk_d='0').  On that edge the controller
-- samples miso (pre-edge value) and we sample mosi (pre-edge value) and then
-- present the next miso bit, which the controller samples on the next event.
--
-- Supported: CMD0, CMD8 (R7 echo), CMD55/ACMD41, CMD58 (OCR, CCS=1), CMD59,
-- CMD17, CMD24, CMD25 (+FC/FD tokens), CMD23, CMD12; others answer R1=0x04.
-- Addresses are treated as block numbers (SDHC); HYPPO's misaligned-read
-- probe therefore succeeds and it selects SDHC mode.
--------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity sd_emu is
  generic (
    -- false: SD bus in the SAME clock domain as clk (MEGA65 controller).
    -- true:  SD bus from another clock domain (e.g. M2M's SimpleSDHC on its
    --        25 MHz clock): cs/sclk/mosi pass 2-FF synchronisers first.
    --        clk must be >= ~8x the SCLK rate (100 MHz for 12.5 MHz SCLK).
    SYNC_IN : boolean := false
  );
  port (
    clk      : in  std_logic;
    -- SD SPI bus from the MEGA65 controller
    sd_cs_n  : in  std_logic;
    sd_sclk  : in  std_logic;
    sd_mosi  : in  std_logic;
    sd_miso  : out std_logic;
    -- request interface to the server
    rd_req   : out std_logic;              -- read pending
    wr_req   : out std_logic;              -- write block captured, awaiting ack
    req_lba  : out unsigned(31 downto 0);
    req_seq  : out unsigned(7 downto 0);   -- +1 per request
    rd_ready : in  std_logic;              -- read buffer filled for this request
    rd_error : in  std_logic;              -- server: sector out of range -> error token
    wr_ack   : in  std_logic;              -- one-clock pulse: write consumed
    wr_nak   : in  std_logic := '0';       -- x16-k325t: the server refused the write block (level,
                                           -- like wr_ack): busy ends and the card's next data
                                           -- command (CMD17 / CMD24) fails with R1 = $20
    abort    : in  std_logic := '0';       -- x16-k325t: machine reset (any clock, level): drops a
                                           -- pending request (a refused write no longer keeps the
                                           -- card busy until the core is reloaded)
    -- read buffer (filled by the server), synchronous read
    rbuf_addr : out unsigned(8 downto 0);
    rbuf_data : in  std_logic_vector(7 downto 0);
    -- write buffer (filled by us)
    wbuf_we   : out std_logic;
    wbuf_addr : out unsigned(8 downto 0);
    wbuf_data : out std_logic_vector(7 downto 0);
    -- status / debug
    inited    : out std_logic;
    cmd_count : out unsigned(7 downto 0);
    last_cmd  : out unsigned(7 downto 0)
  );
end entity;

architecture rtl of sd_emu is

  type mode_t is (M_IDLE, M_CMD, M_RESP, M_RD_WAIT, M_RD_DATA, M_RD_ERR, M_W_RX,
                  M_W_RESP, M_W_BUSY, M_W_REL);
  type after_t is (A_IDLE, A_READ, A_WRITE);
  type wsub_t is (W_TOKEN, W_DATA, W_CRC);
  type q_t is array (0 to 5) of std_logic_vector(7 downto 0);

  signal mode    : mode_t := M_IDLE;
  signal nxt_act : after_t := A_IDLE;
  signal wsub    : wsub_t := W_TOKEN;
  signal multi   : std_logic := '0';

  signal sclk_d  : std_logic := '0';
  signal cs_d    : std_logic := '1';

  -- MISO transmitter
  signal miso_r  : std_logic := '1';
  signal tx_sr   : std_logic_vector(7 downto 0) := (others => '1');
  signal tx_left : integer range 0 to 7 := 0;

  -- response queue
  signal q       : q_t := (others => x"FF");
  signal q_len   : integer range 0 to 6 := 0;
  signal q_idx   : integer range 0 to 6 := 0;

  -- command receiver
  signal cmd_sr  : std_logic_vector(47 downto 0) := (others => '1');
  signal cmd_cnt : integer range 0 to 48 := 0;

  -- byte receiver (write data)
  signal rx_sr   : std_logic_vector(7 downto 0) := (others => '1');
  signal rx_cnt  : integer range 0 to 7 := 0;
  signal tok_sr  : std_logic_vector(7 downto 0) := (others => '1');

  signal idx     : unsigned(9 downto 0) := (others => '0');
  signal crc_cnt : integer range 0 to 2 := 0;

  signal inited_r : std_logic := '0';
  signal app_r    : std_logic := '0';
  signal rd_req_r : std_logic := '0';
  -- x16-k325t refused-write state (see the wr_nak port).  The X16's driver never reads a data
  -- response, so a refused block can only be reported by the card's NEXT answers:
  --   err_next  every CMD17 / CMD24 fails (R1 = $20: the driver's read times out in ~0.35 s, its
  --             write sees R1 /= 0 at once) and CMD13 reports an error (R2 byte 2 = $04), so CMDR-DOS
  --             re-initialises the card at its next LISTEN / TALK and drops all its cached state;
  --   err_seen  a CMD17 / CMD24 has failed, i.e. CMDR-DOS has been told.  CMD0 clears both only
  --             then; before (the refused block was the operation's last write, so nothing failed
  --             and CMDR-DOS reported 00, OK) a re-initialisation leaves err_next set, so the next
  --             command that reads or writes the card fails -- with all of the DOS's caches dropped
  --             by that re-initialisation, it cannot be served from them.  A CMD0 is never failed:
  --             a card that does not initialise makes CMDR-DOS hand device 8 to the IEC bus, where
  --             BASIC's status read (ptstat4) waits forever.
  signal err_next : std_logic := '0';
  signal err_seen : std_logic := '0';
  signal abort_s  : std_logic_vector(1 downto 0) := "00";
  signal wr_req_r : std_logic := '0';
  signal lba_r    : unsigned(31 downto 0) := (others => '0');
  signal seq_r    : unsigned(7 downto 0) := (others => '0');
  signal ack_l    : std_logic := '0';
  signal cmd_count_r : unsigned(7 downto 0) := (others => '0');
  signal last_cmd_r  : unsigned(7 downto 0) := (others => '0');
  signal crc16       : std_logic_vector(15 downto 0) := (others => '0');

  signal cs_in, sclk_in, mosi_in : std_logic;
  signal in_s1, in_s2 : std_logic_vector(2 downto 0) := "011";
  attribute ASYNC_REG : string;
  attribute ASYNC_REG of in_s1, in_s2 : signal is "TRUE";
  attribute ASYNC_REG of abort_s : signal is "TRUE";

  -- CRC16-CCITT (x^16+x^12+x^5+1, init 0, MSB first) of the data block, as a
  -- real card sends it; M2M's SimpleSDHC enables CRC (CMD59) and checks it.
  function crc16_byte(c : std_logic_vector(15 downto 0); b : std_logic_vector(7 downto 0))
    return std_logic_vector is
    variable r : std_logic_vector(15 downto 0) := c;
    variable f : std_logic;
  begin
    for i in 7 downto 0 loop
      f := r(15) xor b(i);
      r := r(14 downto 0) & '0';
      if f = '1' then r := r xor x"1021"; end if;
    end loop;
    return r;
  end function;

begin

  gen_direct : if not SYNC_IN generate
    cs_in <= sd_cs_n; sclk_in <= sd_sclk; mosi_in <= sd_mosi;
  end generate;
  gen_sync : if SYNC_IN generate
    process (clk)
    begin
      if rising_edge(clk) then
        in_s1 <= sd_cs_n & sd_sclk & sd_mosi;
        in_s2 <= in_s1;
      end if;
    end process;
    cs_in <= in_s2(2); sclk_in <= in_s2(1); mosi_in <= in_s2(0);
  end generate;

  sd_miso   <= miso_r;
  rd_req    <= rd_req_r;
  wr_req    <= wr_req_r;
  req_lba   <= lba_r;
  req_seq   <= seq_r;
  inited    <= inited_r;
  rbuf_addr <= idx(8 downto 0);
  cmd_count <= cmd_count_r;
  last_cmd  <= last_cmd_r;

  process (clk)
    variable ev     : boolean;
    variable nb     : std_logic_vector(7 downto 0);
    variable full   : std_logic_vector(47 downto 0);
    variable ci     : integer range 0 to 63;
    variable arg    : std_logic_vector(31 downto 0);
    variable r1     : std_logic_vector(7 downto 0);
    variable byte_v : std_logic_vector(7 downto 0);

    -- present byte b: bit 7 now, the rest on the following events
    procedure load_byte(b : std_logic_vector(7 downto 0)) is
    begin
      miso_r  <= b(7);
      tx_sr   <= b(6 downto 0) & '1';
      tx_left <= 7;
    end procedure;

  begin
    if rising_edge(clk) then
      wbuf_we <= '0';
      sclk_d  <= sclk_in;
      cs_d    <= cs_in;
      if wr_ack = '1' then
        ack_l <= '1';
      end if;
      -- x16-k325t: a captured write stays pending through a deselect (the X16's driver deselects
      -- right after the CRC without reading the data response); its ack can then arrive in any
      -- mode: it ends the pending write here unless M_W_BUSY handles it itself
      if ack_l = '1' and wr_req_r = '1' and mode /= M_W_BUSY then
        ack_l    <= '0';
        wr_req_r <= '0';
      end if;
      -- x16-k325t: a refused block: no busy any more (M_W_BUSY releases on wr_req = 0), and the next
      -- data command reports the failure (the X16's driver never reads the data response)
      if wr_nak = '1' and wr_req_r = '1' then
        wr_req_r <= '0';
        ack_l    <= '0';
        err_next <= '1';
        err_seen <= '0';
      end if;
      abort_s <= abort_s(0) & abort;

      ev := (sclk_in = '1' and sclk_d = '0');

      if abort_s(1) = '1' then
        -- x16-k325t: the machine is in reset: no request survives it
        mode     <= M_IDLE;
        miso_r   <= '1';
        cmd_cnt  <= 0;
        rd_req_r <= '0';
        wr_req_r <= '0';
        ack_l    <= '0';
        err_next <= '0';
        err_seen <= '0';
      elsif cs_in = '1' and cs_d = '0' then
        -- Deselect: abandon whatever was going on.
        mode     <= M_IDLE;
        miso_r   <= '1';
        cmd_cnt  <= 0;
        rd_req_r <= '0';
      elsif ev then
        case mode is

          when M_IDLE | M_CMD =>
            miso_r <= '1';
            if mode = M_IDLE then
              if wr_req_r = '1' then
                -- x16-k325t: a write is still being stored: busy (MISO low) as a real card, which
                -- the driver's wait_ready (clocking until it reads $FF) waits out; no command yet
                miso_r <= '0';
              elsif mosi_in = '0' then     -- start bit of a command
                cmd_sr  <= cmd_sr(46 downto 0) & mosi_in;
                cmd_cnt <= 1;
                mode    <= M_CMD;
              end if;
            else
              full := cmd_sr(46 downto 0) & mosi_in;
              cmd_sr <= full;
              if cmd_cnt /= 47 then
                cmd_cnt <= cmd_cnt + 1;
              else
                -- full 48-bit command received; decode
                cmd_cnt <= 0;
                ci  := to_integer(unsigned(full(45 downto 40)));
                arg := full(39 downto 8);
                cmd_count_r <= cmd_count_r + 1;
                last_cmd_r    <= to_unsigned(ci, 8);
                last_cmd_r(7) <= app_r;  -- bit 7 = ACMD
                r1 := "0000000" & not inited_r;
                q(0) <= x"FF";          -- Ncr: one byte of 1s
                q(1) <= r1;
                q_len <= 2;
                nxt_act <= A_IDLE;
                app_r <= '0';
                case ci is
                  when 0 =>
                    inited_r <= '0';
                    q(1) <= x"01";
                    if err_next = '0' or err_seen = '1' then   -- x16-k325t: see err_next
                      err_next <= '0';
                      err_seen <= '0';
                    end if;
                  when 8 =>
                    q(2) <= x"00"; q(3) <= x"00";
                    q(4) <= "0000" & arg(11 downto 8);
                    q(5) <= arg(7 downto 0);
                    q_len <= 6;
                  when 55 =>
                    app_r <= '1';
                  when 41 =>
                    if app_r = '1' then
                      inited_r <= '1';
                      q(1) <= x"00";
                    else
                      q(1) <= x"04";
                    end if;
                  when 58 =>
                    q(2) <= x"C0"; q(3) <= x"FF"; q(4) <= x"80"; q(5) <= x"00";
                    q_len <= 6;
                  when 59 | 23 | 12 | 16 =>
                    null;
                  when 13 =>
                    -- SEND_STATUS (R2 = R1 + one status byte, both 0 once initialised).  The X16
                    -- DOS sends CMD13 before every access to see whether the card is still the
                    -- same one; "illegal command" made it remount and fail the access
                    -- (x16-k325t, 2026-12-04)
                    q(2) <= x"00";
                    if err_next = '1' then          -- x16-k325t: after a refused write:
                      q(2) <= x"04";                -- "error" -> DOS re-initialises, drops its caches
                    end if;
                    q_len <= 3;
                  when 17 =>
                    if err_next = '1' then          -- x16-k325t: report the refused write
                      q(1) <= x"20";                -- R1: address error; no data phase (the
                      err_seen <= '1';              -- driver then times out waiting for $FE)
                    else
                    q(1)  <= x"00";
                    nxt_act <= A_READ;
                    lba_r <= unsigned(arg);
                    end if;
                  when 24 =>
                    if err_next = '1' then          -- x16-k325t: report the refused write
                      q(1) <= x"20";                -- the driver checks R1 = 0 -> WRITE ERROR
                      err_seen <= '1';
                    else
                    -- x16-k325t: single-block writes only.  CMDR-DOS issues CMD24 (fat32/sdcard.s,
                    -- sdcard_write_sector) and never CMD25; a multi-block write is answered
                    -- "illegal command" instead of being accepted (and possibly lost)
                    q(1)  <= x"00";
                    nxt_act <= A_WRITE;
                    lba_r <= unsigned(arg);
                    multi <= '0';
                    end if;
                  when others =>
                    q(1) <= r1 or x"04";   -- illegal command
                end case;
                -- The controller samples the first response bit on the next
                -- event, so present the first queued byte (0xFF) now.
                load_byte(x"FF");
                q_idx <= 1;
                mode  <= M_RESP;
              end if;
            end if;

          when M_RESP =>
            if tx_left /= 0 then
              miso_r  <= tx_sr(7);
              tx_sr   <= tx_sr(6 downto 0) & '1';
              tx_left <= tx_left - 1;
            elsif q_idx < q_len then
              load_byte(q(q_idx));
              q_idx <= q_idx + 1;
            else
              -- response finished (its last bit was sampled on this event)
              case nxt_act is
                when A_IDLE =>
                  miso_r <= '1';
                  mode   <= M_IDLE;
                when A_READ =>
                  rd_req_r <= '1';
                  seq_r    <= seq_r + 1;
                  load_byte(x"FF");      -- the controller's "prime" byte
                  mode     <= M_RD_WAIT;
                when A_WRITE =>
                  miso_r <= '1';
                  rx_cnt <= 0;
                  wsub   <= W_TOKEN;
                  mode   <= M_W_RX;
              end case;
            end if;

          when M_RD_WAIT | M_RD_DATA =>
            if mosi_in = '0' then
              -- Host abandoned the read and is sending a new command.
              rd_req_r <= '0';
              miso_r   <= '1';
              cmd_sr   <= cmd_sr(46 downto 0) & mosi_in;
              cmd_cnt  <= 1;
              mode     <= M_CMD;
            elsif tx_left /= 0 then
              miso_r  <= tx_sr(7);
              tx_sr   <= tx_sr(6 downto 0) & '1';
              tx_left <= tx_left - 1;
            elsif mode = M_RD_WAIT then
              if rd_error = '1' then
                -- Data error token "out of range" (0000_1000): the controller
                -- reports an error, exactly like a real card read past its end.
                load_byte(x"08");
                mode <= M_RD_ERR;
              elsif rd_ready = '1' then
                load_byte(x"FE");        -- start token
                idx  <= (others => '0'); -- prefetch byte 0
                crc16 <= (others => '0');
                mode <= M_RD_DATA;
              else
                load_byte(x"FF");
              end if;
            else
              if idx < 512 then
                load_byte(rbuf_data);
                crc16 <= crc16_byte(crc16, rbuf_data);
                idx <= idx + 1;
              elsif idx = 512 then
                load_byte(crc16(15 downto 8));   -- CRC16 (the MEGA65 ignores it)
                idx <= idx + 1;
              elsif idx = 513 then
                load_byte(crc16(7 downto 0));
                idx <= idx + 1;
              else
                rd_req_r <= '0';
                miso_r   <= '1';
                mode     <= M_IDLE;
              end if;
            end if;

          when M_RD_ERR =>
            if tx_left /= 0 then
              miso_r  <= tx_sr(7);
              tx_sr   <= tx_sr(6 downto 0) & '1';
              tx_left <= tx_left - 1;
            else
              rd_req_r <= '0';
              miso_r   <= '1';
              mode     <= M_IDLE;
            end if;

          when M_W_RX =>
            miso_r <= '1';
            byte_v := rx_sr(6 downto 0) & mosi_in;
            rx_sr  <= byte_v;
            if wsub = W_TOKEN then
              -- Token search uses a sliding window, not byte alignment: the
              -- controller emits 3 extra SCLK pulses (DESELECT) between the
              -- blocks of a CMD25, but none before the stop token.
              -- Single block: FE.  Multi block: FC (data) / FD (stop).
              -- Neither can false-match inside 0xFF..token sequences.
              byte_v := tok_sr(6 downto 0) & mosi_in;
              tok_sr <= byte_v;
              rx_cnt <= 0;
              if (multi = '0' and byte_v = x"FE") or (multi = '1' and byte_v = x"FC") then
                idx    <= (others => '0');
                tok_sr <= (others => '1');
                wsub   <= W_DATA;
              elsif multi = '1' and byte_v = x"FD" then
                tok_sr <= (others => '1');
                mode   <= M_IDLE;        -- stop transmission; not busy
              end if;
            elsif rx_cnt /= 7 then
              rx_cnt <= rx_cnt + 1;
            else
              rx_cnt <= 0;
              case wsub is
                when W_TOKEN =>
                  null;
                when W_DATA =>
                  wbuf_we   <= '1';
                  wbuf_addr <= idx(8 downto 0);
                  wbuf_data <= byte_v;
                  if idx = 511 then
                    crc_cnt <= 0;
                    wsub    <= W_CRC;
                  end if;
                  idx <= idx + 1;
                when W_CRC =>
                  if crc_cnt = 0 then
                    crc_cnt <= 1;
                  else
                    -- x16-k325t: the block is complete with its CRC: hand it to the bridge NOW.
                    -- Until 2026-12-04 wr_req rose only after the data response had been clocked
                    -- out; the X16's driver never clocks it (it deselects after the CRC), so every
                    -- X16 write was dropped silently by the deselect while the X16 believed it done.
                    wr_req_r <= '1';
                    seq_r    <= seq_r + 1;
                    ack_l    <= '0';
                    load_byte(x"E5");    -- data response: accepted
                    mode <= M_W_RESP;
                  end if;
              end case;
            end if;

          when M_W_RESP =>
            if tx_left /= 0 then
              miso_r  <= tx_sr(7);
              tx_sr   <= tx_sr(6 downto 0) & '1';
              tx_left <= tx_left - 1;
            else
              miso_r   <= '0';           -- busy (wr_req is up since the CRC)
              mode     <= M_W_BUSY;
            end if;

          when M_W_BUSY =>
            if ack_l = '1' or wr_req_r = '0' then
              ack_l    <= '0';
              wr_req_r <= '0';
              miso_r   <= '1';           -- release busy
              mode     <= M_W_REL;
            else
              miso_r <= '0';
            end if;

          when M_W_REL =>
            -- The controller sampled the '1' on this event and leaves WR_WAIT.
            miso_r <= '1';
            if multi = '1' then
              lba_r  <= lba_r + 1;
              rx_cnt <= 0;
              wsub   <= W_TOKEN;
              mode   <= M_W_RX;
            else
              mode <= M_IDLE;
            end if;

        end case;
      end if;
    end if;
  end process;

end architecture;
