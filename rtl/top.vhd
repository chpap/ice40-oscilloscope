-- VGA oscilloscope for the Olimex iCE40HX8K-EVB with the iCE40-IO add-on.
--
-- Board conventions (clock, buttons, LEDs, VGA pins, build flow) follow the
-- Olimex demos in OLIMEX/iCE40HX8K-EVB (demo/ice40hx8k-evb, demo/ice40-io-video).
-- Screen layout (64x48 px graticule, green trace on black, dim grid) follows
-- ricsrdocasro/FPGA-Oscilloscope.
--
-- Signal input: ADC08100 on the Olimex iCE40-ADC module (100 MS/s, 8 bit),
-- plugged into the EVB's 34-pin bus. Set USE_ADC = 0 to use the internal test
-- waveform instead: a 29.6 MHz sine, FM-modulated by a 1 kHz tone with
-- +-2.5 kHz deviation (test_signal.vhd).
-- The ADC pins are DDR inputs, captured on both clock edges; ADC_RISE selects
-- which capture is used (0 = falling edge, the default; see adc_dac_bus.vhd).
--
-- Display: with USE_DEMOD = 1 (default) the input goes through an 8-bit
-- narrowband FM receiver for the 10 m band (fm_demod.vhd: sine/cosine NCO
-- mixer, integrate-and-dump, CORDIC phase difference) and the trace is the
-- demodulated signal, 20 kS/s, mid-screen = the tuned frequency, up = higher.
-- USE_DEMOD = 0 shows the input itself at 100 MS/s.
--
--   BUT1 : next timebase (sample rate divided by 1, 2, 4 ... 32768, then
--          wraps), on release. Held for ~0.7 s: next 10 kHz channel instead
--          (29.510 .. 29.700 MHz, then wraps; starts at 29.600 MHz), and
--          one more every ~0.34 s while it stays down. The bar at the top
--          left shows the channel: 1 block = 29.510 MHz, 10 = 29.600 MHz,
--          20 = 29.700 MHz.
--   BUT2 : run / hold
--   LED1 : on when the trace is locked to a real trigger (off = auto-trigger)
--   LED2 : on while running
--
-- Output: with USE_DAC = 1 the Olimex iCE40-DAC (THS5641A), which shares
-- D0..D7 with the ADC, gets the FM receiver's output (USE_DEMOD = 1: one
-- 8-bit value per 50 us, 128 = tuned frequency, the same as the trace) or
-- the internal test waveform (USE_DEMOD = 0). The bus is turned around for
-- one 25 MHz period per DAC write (see adc_dac_bus.vhd), so with the
-- receiver the ADC still runs at 100 MS/s apart from 3 held samples in 5000;
-- with the test waveform it is written every period and the ADC runs at
-- 25 MS/s.
--
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

entity top is
    generic (
        USE_ADC : natural := 1;
        USE_DAC : natural := 1;
        USE_DEMOD : natural := 1;
        ADC_RISE  : natural := 0;
        -- shortened by the testbench to keep simulations short
        BTN_LOCKOUT_BITS : positive := 18;   -- button debounce, 2^18 pixel clocks ~ 10 ms
        LONG_PRESS_BITS  : positive := 24;   -- BUT1 long press, 2^24 pixel clocks ~ 0.67 s
        AUTO_BITS        : positive := 25    -- auto-trigger after 2^25 sample clocks ~ 335 ms
    );
    port (
        CLK100MHz : in  std_logic;
        BUT1      : in  std_logic;
        BUT2      : in  std_logic;
        LED1      : out std_logic;
        LED2      : out std_logic;
        vga_r     : out std_logic_vector(2 downto 0);
        vga_g     : out std_logic_vector(2 downto 0);
        vga_b     : out std_logic_vector(2 downto 0);
        vga_hs    : out std_logic;
        vga_vs    : out std_logic;
        adc_clk   : out std_logic;
        adc_oe_n  : out std_logic;
        dac_clk   : out std_logic;
        adc_d     : inout std_logic_vector(7 downto 0)   -- shared ADC / DAC data bus
    );
end entity;

architecture rtl of top is
    -- FM receiver channels: the 10 m FM segment (IARU Region 1), 29.510 ..
    -- 29.700 MHz in 10 kHz steps, starting at the 29.600 MHz calling channel.
    -- 29.6 MHz is below 50 MHz, so it is tuned directly at 100 MS/s.
    constant CH_FIRST_KHZ : natural := 29510;
    constant CH_STEP_KHZ  : natural := 10;
    constant N_CH         : natural := 20;
    constant CH_START     : natural := 9;      -- 29.600 MHz
    type inc_t is array (0 to N_CH - 1) of unsigned(31 downto 0);
    -- tuning word = f * 2^32 / 100 MHz (< 2^31 below 50 MHz)
    function lo_table return inc_t is
        variable t : inc_t;
    begin
        for i in t'range loop
            t(i) := to_unsigned(integer(round(real(CH_FIRST_KHZ + i * CH_STEP_KHZ)
                                              * 1.0e3 * 2.0**32 / 1.0e8)), 32);
        end loop;
        return t;
    end function;
    constant LO_INC_TABLE : inc_t := lo_table;
    function to_sl(b : boolean) return std_logic is
    begin
        if b then return '1'; else return '0'; end if;
    end function;
    constant RISE : std_logic := to_sl(ADC_RISE /= 0);

    -- pixel clock domain
    signal clk_div  : unsigned(1 downto 0) := (others => '0');
    signal clk      : std_logic;
    signal rst_cnt  : unsigned(7 downto 0) := (others => '0');
    signal rst      : std_logic;
    signal but2_p   : std_logic;
    signal but1_h, but1_q : std_logic := '0';
    signal but1_t   : unsigned(LONG_PRESS_BITS downto 0) := (others => '0');  -- BUT1 hold time
    signal freq_idx : unsigned(4 downto 0) := to_unsigned(CH_START, 5);  -- channel
    signal but1_rep : unsigned(LONG_PRESS_BITS - 2 downto 0) := (others => '0');  -- auto-repeat
    signal marker   : std_logic;
    signal timebase : unsigned(3 downto 0) := (others => '0');
    signal run      : std_logic := '1';

    -- sample clock domain
    signal s_clk      : std_logic;
    signal s_rst_sync : std_logic_vector(1 downto 0) := "11";
    signal s_rst      : std_logic;
    signal adc_sample, test_sample, sample : unsigned(7 downto 0);
    signal dac_val    : unsigned(7 downto 0);   -- value for the DAC
    signal dac_req    : std_logic;              -- DAC update request
    signal fi_s1, fi_s : unsigned(4 downto 0) := to_unsigned(CH_START, 5);
    signal lo_inc     : unsigned(31 downto 0) := (others => '0');
    signal demod      : unsigned(7 downto 0);
    signal demod_en   : std_logic;
    signal src        : unsigned(7 downto 0);
    signal src_en     : std_logic;
    signal tb_s1, tb_s : unsigned(3 downto 0) := (others => '0');
    signal dec_cnt    : unsigned(14 downto 0) := (others => '0');
    signal dec_mask   : unsigned(14 downto 0) := (others => '0');
    signal sample_en  : std_logic := '0';
    signal sample_d   : unsigned(7 downto 0) := (others => '0');

    -- VGA / render
    signal hcount, vcount : unsigned(9 downto 0);
    signal de, hs, vs, frame_start : std_logic;
    signal rd_data   : unsigned(7 downto 0);
    signal triggered : std_logic;
    signal x1, y1    : unsigned(9 downto 0) := (others => '0');
    signal de1, hs1, vs1 : std_logic := '0';
    signal s15       : unsigned(11 downto 0);
    signal y_cur, y_lo, y_hi : unsigned(9 downto 0);
    signal y_last    : unsigned(9 downto 0) := (others => '0');
    signal trace, grid_v, grid_h, grid, axis : std_logic;
begin
    -- ---- Clock: 100 MHz / 4 = 25 MHz pixel clock, as in the Olimex VGA demo ----
    -- Clocked by s_clk (= CLK100MHz) like all 100 MHz logic, so simulation sees
    -- clk_div change in the same delta as the registers that read it.
    process (s_clk)
    begin
        if rising_edge(s_clk) then
            clk_div <= clk_div + 1;
        end if;
    end process;
    clk <= clk_div(1);

    -- ---- Power-on reset ----
    rst <= not rst_cnt(7);
    process (clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                rst_cnt <= rst_cnt + 1;
            end if;
        end if;
    end process;

    -- ---- Buttons ----
    u_but1 : entity work.button generic map (LOCKOUT_BITS => BTN_LOCKOUT_BITS)
        port map (clk => clk, btn_n => BUT1, pressed => open, held => but1_h);
    u_but2 : entity work.button generic map (LOCKOUT_BITS => BTN_LOCKOUT_BITS)
        port map (clk => clk, btn_n => BUT2, pressed => but2_p, held => open);

    -- BUT1: a short press steps the timebase when released; holding it for
    -- 2^LONG_PRESS_BITS pixel clocks steps to the next channel right away
    -- (and again every 2^(LONG_PRESS_BITS - 1) clocks while held) and leaves
    -- the timebase alone.
    process (clk)
    begin
        if rising_edge(clk) then
            but1_q <= but1_h;
            if but1_h = '1' then
                if but1_t(LONG_PRESS_BITS) = '0' then
                    but1_t <= but1_t + 1;
                end if;
                if but1_t(LONG_PRESS_BITS) = '1' then
                    but1_rep <= but1_rep + 1;
                end if;
                if but1_t = 2**LONG_PRESS_BITS - 1 or but1_rep = 2**(LONG_PRESS_BITS - 1) - 1 then
                    if freq_idx = N_CH - 1 then
                        freq_idx <= (others => '0');
                    else
                        freq_idx <= freq_idx + 1;
                    end if;
                end if;
            else
                but1_t   <= (others => '0');
                but1_rep <= (others => '0');
                if but1_q = '1' and but1_t(LONG_PRESS_BITS) = '0' then
                    timebase <= timebase + 1;
                end if;
            end if;
            if but2_p = '1' then
                run <= not run;
            end if;
        end if;
    end process;

    -- ---- Sample clock domain: 100 MHz straight from the oscillator ----
    s_clk <= CLK100MHz;
    process (s_clk)
    begin
        if rising_edge(s_clk) then
            s_rst_sync <= s_rst_sync(0) & rst;
        end if;
    end process;
    s_rst <= s_rst_sync(1);

    -- ADC in and DAC out on the shared bus. clk_div gives the position in the
    -- 25 MHz pixel period, so the bus is turned around once per pixel clock.
    u_bus : entity work.adc_dac_bus
        generic map (USE_DAC => USE_DAC /= 0)
        port map (
            clk => s_clk, phase => clk_div, bus_d => adc_d,
            adc_clk => adc_clk, adc_oe_n => adc_oe_n, dac_clk => dac_clk,
            dac_data => dac_val, dac_req => dac_req, edge_rise => RISE, sample => adc_sample
        );
    u_sig : entity work.test_signal
        port map (clk => s_clk, sample => test_sample);
    sample <= adc_sample when USE_ADC /= 0 else test_sample;

    -- ---- FM receiver: full 8-bit samples ----
    -- freq_idx changes only on a button press, so a 2-FF synchroniser per bit
    -- is fine (worst case one odd tuning word for a clock).
    process (s_clk)
    begin
        if rising_edge(s_clk) then
            fi_s1  <= freq_idx;
            fi_s   <= fi_s1;
            lo_inc <= LO_INC_TABLE(to_integer(fi_s));
        end if;
    end process;

    g_demod : if USE_DEMOD /= 0 generate
        u_fm : entity work.fm_demod
            port map (clk => s_clk, inc => lo_inc, x_in => sample,
                      demod => demod, demod_en => demod_en);
        src    <= demod;
        src_en <= demod_en;
        -- DAC: the receiver output, one bus turnaround per new value (20 kS/s)
        dac_val <= demod;
        dac_req <= demod_en;
    else generate
        src    <= sample;
        src_en <= '1';
        -- DAC: the test waveform, updated every 25 MHz period
        dac_val <= test_sample;
        dac_req <= '1';
    end generate;

    -- Timebase: keep one sample in 2^timebase. timebase changes rarely, so a
    -- 2-FF synchroniser per bit is fine (worst case one odd capture).
    process (s_clk)
    begin
        if rising_edge(s_clk) then
            tb_s1     <= timebase;
            tb_s      <= tb_s1;
            dec_mask  <= shift_left(to_unsigned(1, 15), to_integer(tb_s)) - 1;
            sample_en <= '0';
            if src_en = '1' then
                dec_cnt <= dec_cnt + 1;
                if (dec_cnt and dec_mask) = 0 then
                    sample_en <= '1';
                end if;
                sample_d <= src;
            end if;
        end if;
    end process;

    -- ---- VGA timing ----
    u_vga : entity work.vga_timing
        port map (
            clk => clk, rst => rst, hcount => hcount, vcount => vcount,
            de => de, hsync => hs, vsync => vs, frame_start => frame_start
        );

    -- ---- Capture ----
    u_cap : entity work.scope_capture
        generic map (AUTO_BITS => AUTO_BITS)
        port map (
            s_clk => s_clk, s_rst => s_rst, sample => sample_d, sample_en => sample_en,
            run => run, trig_level => to_unsigned(128, 8), triggered => triggered,
            p_clk => clk, frame_start => frame_start,
            rd_addr => hcount, rd_data => rd_data
        );

    LED1 <= triggered;
    LED2 <= run;

    -- ---- Render (2-stage pipeline: RAM read, then compare) ----
    -- stage 1: RAM output valid for column x
    process (clk)
    begin
        if rising_edge(clk) then
            x1 <= hcount; y1 <= vcount; de1 <= de; hs1 <= hs; vs1 <= vs;
        end if;
    end process;

    -- Map 8-bit sample to screen row: 0 -> 479, 255 -> 1  (y = 479 - s*15/8)
    s15   <= (rd_data & "0000") - ("0000" & rd_data);
    y_cur <= to_unsigned(479, 10) - ('0' & s15(11 downto 3));

    -- Connect consecutive samples with a vertical segment so steep edges stay visible.
    process (clk)
    begin
        if rising_edge(clk) then
            if de1 = '1' then
                y_last <= y_cur;          -- y of previous column
            end if;
        end if;
    end process;
    y_lo  <= y_cur when x1 = 0 else y_last when y_last < y_cur else y_cur;
    y_hi  <= y_cur when x1 = 0 else y_cur  when y_last < y_cur else y_last;
    trace <= '1' when y1 + 1 >= y_lo and y1 <= y_hi + 1 else '0';   -- 1 px thickening

    -- Graticule every 64 px horizontally / 48 px vertically, dotted, plus solid centre axes.
    grid_v <= '1' when x1(5 downto 0) = 0 or x1 = 639 else '0';
    grid_h <= '1' when y1 mod to_unsigned(48, 10) = 0 or y1 = 479 else '0';
    grid   <= '1' when (grid_v = '1' and y1(1 downto 0) = 0) or (grid_h = '1' and x1(1 downto 0) = 0) else '0';
    axis   <= '1' when x1 = 320 or y1 = 240 else '0';

    -- Channel: freq_idx + 1 blocks of 6 x 4 px at the top left.
    marker <= '1' when USE_DEMOD /= 0 and y1 >= 4 and y1 < 8 and x1 >= 8
                       and x1 < 8 * (to_integer(freq_idx) + 2) and x1(2 downto 0) < 6
              else '0';

    process (clk)
    begin
        if rising_edge(clk) then
            vga_hs <= hs1;
            vga_vs <= vs1;
            if de1 = '0' then
                vga_r <= "000"; vga_g <= "000"; vga_b <= "000";
            elsif marker = '1' then
                vga_r <= "111"; vga_g <= "111"; vga_b <= "111";
            elsif trace = '1' then                      -- green, yellow when held
                if run = '1' then
                    vga_r <= "000"; vga_g <= "111"; vga_b <= "000";
                else
                    vga_r <= "111"; vga_g <= "111"; vga_b <= "000";
                end if;
            elsif axis = '1' then
                vga_r <= "010"; vga_g <= "010"; vga_b <= "010";
            elsif grid = '1' then
                vga_r <= "001"; vga_g <= "001"; vga_b <= "001";
            else
                vga_r <= "000"; vga_g <= "000"; vga_b <= "000";
            end if;
        end if;
    end process;
end architecture;
