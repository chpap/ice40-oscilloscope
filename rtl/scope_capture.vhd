-- Triggered capture into a ping-pong sample buffer (block RAM).
--
-- Write side runs in the sample clock domain (100 MHz), read side in the
-- pixel clock domain (25 MHz). One bank is filled with 640 samples after a
-- rising-edge trigger while the other bank is displayed; banks swap at the
-- start of vertical blanking so the picture never tears.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity scope_capture is
    generic (
        N_SAMPLES : positive := 640;
        AUTO_BITS : positive := 25     -- auto-trigger after 2^25 sample clocks (~335 ms at 100 MHz)
    );
    port (
        -- sample clock domain
        s_clk       : in  std_logic;
        s_rst       : in  std_logic;
        sample      : in  unsigned(7 downto 0);
        sample_en   : in  std_logic;   -- decimated sample strobe (timebase)
        run         : in  std_logic;   -- '0' = hold the current trace (synchronised inside)
        trig_level  : in  unsigned(7 downto 0);
        triggered   : out std_logic;   -- last capture started from a real trigger (not auto)
        -- pixel clock domain
        p_clk       : in  std_logic;
        frame_start : in  std_logic;   -- one p_clk pulse at start of vertical blanking
        rd_addr     : in  unsigned(9 downto 0);
        rd_data     : out unsigned(7 downto 0)
    );
end entity;

architecture rtl of scope_capture is
    type state_t is (ARM, FILL, DONE);
    type mem_t is array (0 to 2047) of unsigned(7 downto 0);

    -- crossings into the sample domain
    signal fs_toggle : std_logic := '0';                         -- p_clk: toggles every frame
    signal fs_sync   : std_logic_vector(2 downto 0) := (others => '0');
    signal run_sync  : std_logic_vector(1 downto 0) := (others => '0');
    signal s_frame, s_run : std_logic;

    -- buffer
    signal mem         : mem_t := (others => (others => '0'));   -- iCE40 BRAM powers up as zeros
    signal state       : state_t := ARM;
    signal wr_bank     : std_logic := '0';
    signal disp_bank_s : std_logic := '1';                       -- s_clk domain
    signal disp_bank_p : std_logic_vector(1 downto 0) := "11";   -- p_clk domain
    signal wr_idx      : unsigned(9 downto 0) := (others => '0');
    signal prev        : unsigned(7 downto 0) := (others => '0');
    signal auto_cnt    : unsigned(AUTO_BITS-1 downto 0) := (others => '0');
    signal trig_r      : std_logic := '0';
    signal trig_edge, we : std_logic;
begin
    process (p_clk)
    begin
        if rising_edge(p_clk) then
            if frame_start = '1' then
                fs_toggle <= not fs_toggle;
            end if;
        end if;
    end process;

    process (s_clk)
    begin
        if rising_edge(s_clk) then
            fs_sync  <= fs_sync(1 downto 0) & fs_toggle;
            run_sync <= run_sync(0) & run;
        end if;
    end process;
    s_frame <= fs_sync(2) xor fs_sync(1);
    s_run   <= run_sync(1);

    trig_edge <= '1' when prev < trig_level and sample >= trig_level else '0';
    we        <= '1' when state = FILL and sample_en = '1' else '0';

    process (s_clk)
    begin
        if rising_edge(s_clk) then
            if we = '1' then
                mem(to_integer(wr_bank & wr_idx)) <= sample;
            end if;
        end if;
    end process;

    -- disp_bank only changes during vertical blanking, so a plain 2-FF
    -- synchroniser is enough on the read side.
    process (p_clk)
    begin
        if rising_edge(p_clk) then
            disp_bank_p <= disp_bank_p(0) & disp_bank_s;
            rd_data     <= mem(to_integer(disp_bank_p(1) & rd_addr));
        end if;
    end process;

    process (s_clk)
    begin
        if rising_edge(s_clk) then
            if sample_en = '1' then
                prev <= sample;
            end if;
            if s_rst = '1' then
                state    <= ARM;
                wr_idx   <= (others => '0');
                auto_cnt <= (others => '0');
            else
                case state is
                    when ARM =>
                        wr_idx <= (others => '0');
                        if s_run = '1' then
                            auto_cnt <= auto_cnt + 1;
                            if sample_en = '1' and trig_edge = '1' then
                                state <= FILL; trig_r <= '1'; auto_cnt <= (others => '0');
                            elsif auto_cnt = (auto_cnt'range => '1') then
                                state <= FILL; trig_r <= '0'; auto_cnt <= (others => '0');
                            end if;
                        end if;
                    when FILL =>
                        if sample_en = '1' then
                            if wr_idx = N_SAMPLES - 1 then
                                state <= DONE;
                            end if;
                            wr_idx <= wr_idx + 1;
                        end if;
                    when DONE =>
                        if s_frame = '1' then
                            disp_bank_s <= wr_bank;
                            wr_bank     <= not wr_bank;
                            state       <= ARM;
                        end if;
                end case;
            end if;
        end if;
    end process;

    triggered <= trig_r;
end architecture;
