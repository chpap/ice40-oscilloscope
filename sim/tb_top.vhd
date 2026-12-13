-- Self-checking testbench for top (VGA oscilloscope).
--
-- Drives every input of top and checks the outputs:
--   CLK100MHz  100 MHz board oscillator
--   adc_d      shared bus: an ADC08100 + 74ALVC244 model drives it while
--              adc_oe_n = 0; a 74ACT244 + THS5641A model latches it on dac_clk.
--              The analog input of the ADC is the DAC output (loopback, like a
--              cable from the DAC BNC to the ADC input; a triangle with
--              USE_DAC = 0), a constant level while the auto-trigger is tested,
--              a 3-step staircase that changes on every ADC sample, or an FM
--              signal in the 10 m band (carrier + 1 kHz tone).
--   BUT1/BUT2  bouncy presses: each must count exactly once. A long BUT1
--              press steps the FM receiver to the next 10 kHz channel.
-- Checks: VGA sync timing, trace pixels on screen, LED1 (trigger) and LED2
-- (run, also checks the debounce), run/hold colour, auto-trigger, ADC/DAC
-- bus turnaround (no contention), DAC setup/hold and the values sent to the
-- DAC (the test sine, which must sweep its whole frequency range). BUT1
-- steps through all 16 timebases; the timebase itself is not visible on the
-- pins, so look at dut/timebase and dut/sample_en in the waveform.
-- USE_DEMOD = 0 (input shown directly), USE_ADC = 1, USE_DAC = 0: the
-- staircase input checks the ADC capture (ADC_RISE selects the edge). At the
-- fastest timebase every ADC sample is one screen column, so the number of
-- trace pixels in a frame is known exactly, and it only comes out right if
-- each sample is captured once and in order.
-- USE_DEMOD = 1 (FM receiver shown): the channel bar must show 29.600 MHz at
-- power-up and 29.610 MHz after a long press, and with USE_ADC = 1,
-- USE_DAC = 0 an FM input on 29.610 MHz must give a flat trace at mid-screen
-- when unmodulated, a flat trace above mid-screen 1 kHz higher, and a 1 kHz
-- tone with +-2.5 kHz deviation across most of the screen.
--
-- Everything is checked from the pins only (no VHDL-2008 external names), so
-- the testbench runs the same on GHDL's mcode and LLVM backends.
-- The button lockout and auto-trigger timeout are shortened through generics
-- and the test sine sweeps 64x faster than on the board; everything else
-- runs at real speed, so one VGA frame is 16.8 ms.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

entity tb_top is
    generic (
        USE_ADC : natural := 1;
        USE_DAC : natural := 1;
        USE_DEMOD : natural := 1;
        ADC_RISE  : natural := 0;
        -- If set, the visible picture is streamed to this file or named pipe
        -- for sim/vga_view.py: one record per line, 2 bytes line number (big
        -- endian) + 640 x 3 bytes R, G, B (0..7).
        VGA_OUT : string := ""
    );
end entity;

architecture sim of tb_top is
    constant T_CLK   : time := 10 ns;          -- 100 MHz
    constant T_PIX   : time := 40 ns;          -- 25 MHz
    constant LOCKOUT : positive := 8;          -- 2^8 pixel clocks = 10.24 us
    constant LONG    : positive := 12;         -- 2^12 pixel clocks = 164 us long press
    constant AUTO    : positive := 16;         -- 2^16 sample clocks = 655 us
    constant SWEEP   : positive := 8;          -- test sine: 2.56 us per sweep step,
                                               -- 29 ms up + 29 ms down (~3.5 frames)

    -- part timing (datasheet typical / max values)
    constant T_ADC_OD : time := 6 ns;          -- ADC08100 output delay after CLK rise (5.9 typ)
                                               -- (with the buffer, data changes 1 ns before
                                               -- the next rising edge, so both capture edges
                                               -- see a settled bus in the simulation)
    constant T_ALVC   : time := 3 ns;          -- 74ALVC244 propagation / enable
    constant T_ACT    : time := 7 ns;          -- 74ACT244 propagation (DAC module)
    constant T_DAC_SU : time := 1 ns;          -- THS5641A setup
    constant T_DAC_H  : time := 1 ns;          -- THS5641A hold

    signal clk100   : std_logic := '0';
    signal but1     : std_logic := '1';
    signal but2     : std_logic := '1';
    signal led1     : std_logic;
    signal led2     : std_logic;
    signal vga_r, vga_g, vga_b : std_logic_vector(2 downto 0);
    signal vga_hs, vga_vs : std_logic;
    signal adc_clk, adc_oe_n, dac_clk : std_logic;
    signal bus_d    : std_logic_vector(7 downto 0);

    -- board models
    signal analog    : unsigned(7 downto 0) := to_unsigned(128, 8);  -- ADC input level
    signal use_const : boolean := false;       -- true: constant ADC input
    signal use_stair : boolean := false;       -- true: staircase, one step per ADC sample
    signal use_fm    : boolean := false;       -- true: FM signal
    signal fm_fc     : natural := 29_610_000;  -- FM carrier, Hz
    signal fm_dev    : natural := 0;           -- FM deviation (1 kHz tone), Hz
    signal adc_pipe0, adc_pipe1, adc_pipe2 : unsigned(7 downto 0) := (others => '0');
    signal adc_out   : std_logic_vector(7 downto 0) := (others => '0');
    signal buf_oe_n  : std_logic := '1';       -- 74ALVC244 OE after its delay
    signal buf_data  : std_logic_vector(7 downto 0) := (others => '0');
    signal dac_in    : std_logic_vector(7 downto 0);  -- DAC pins, after the 74ACT244
    signal dac_val   : unsigned(7 downto 0) := (others => '0');
    signal dac_count : natural := 0;
    signal sine_min  : natural := natural'high;  -- shortest / longest test sine period
    signal sine_max  : natural := 0;             -- seen on the DAC, in 40 ns samples

    -- results: error count shared by all checkers
    type counter_t is protected
        procedure inc;
        impure function value return natural;
    end protected;
    type counter_t is protected body
        variable n : natural := 0;
        procedure inc is begin n := n + 1; end procedure;
        impure function value return natural is begin return n; end function;
    end protected body;
    shared variable errors : counter_t;
    signal done     : boolean := false;

    signal frames      : natural := 0;
    signal trace_px    : natural := 0;         -- green trace pixels in the last full frame
    signal white_px    : natural := 0;         -- tuning marker pixels
    signal row_min     : integer := 0;         -- highest and lowest screen row with
    signal row_max     : integer := 0;         -- green trace pixels
    signal held_px     : natural := 0;         -- yellow trace pixels in the last full frame
    signal held_total  : natural := 0;
    signal pix_clk     : std_logic := '0';     -- pixel sampling clock (see below)

    procedure fail(msg : string) is
    begin
        report msg severity error;
        errors.inc;
    end procedure;
begin
    clk100 <= not clk100 after T_CLK / 2 when not done;

    dut : entity work.top
        generic map (
            USE_ADC => USE_ADC, USE_DAC => USE_DAC, USE_DEMOD => USE_DEMOD, ADC_RISE => ADC_RISE,
            BTN_LOCKOUT_BITS => LOCKOUT, LONG_PRESS_BITS => LONG,
            AUTO_BITS => AUTO, SWEEP_BITS => SWEEP
        )
        port map (
            CLK100MHz => clk100, BUT1 => but1, BUT2 => but2, LED1 => led1, LED2 => led2,
            vga_r => vga_r, vga_g => vga_g, vga_b => vga_b, vga_hs => vga_hs, vga_vs => vga_vs,
            adc_clk => adc_clk, adc_oe_n => adc_oe_n, dac_clk => dac_clk, adc_d => bus_d
        );

    ---------------------------------------------------------------- models
    -- ADC input: the DAC output (loopback), a triangle when the DAC is off,
    -- or a constant level.
    process (clk100)
        variable ramp : unsigned(9 downto 0) := (others => '0');   -- ~98 kHz triangle
    begin
        if rising_edge(clk100) then
            ramp := ramp + 1;
        end if;
        if use_const then
            analog <= to_unsigned(100, 8);
        elsif USE_DAC /= 0 then
            analog <= dac_val;
        elsif ramp(9) = '1' then
            analog <= 40 + (not ramp(8 downto 1));
        else
            analog <= 40 + ramp(8 downto 1);
        end if;
    end process;

    -- ADC08100: samples on the CLK falling edge, data out 2.5 clocks later,
    -- tOD after the rising edge. The staircase input steps 60, 110, 160 on
    -- every sample. The FM signal is 128 +- 100 at fm_fc + fm_dev * sin(1 kHz).
    process (adc_clk)
        variable k  : natural range 0 to 2 := 0;
        variable ph : real := 0.0;
        variable f  : real;
    begin
        if falling_edge(adc_clk) then
            f  := real(fm_fc) + real(fm_dev) * sin(MATH_2_PI * 1.0e3 * real(now / 1 ns) * 1.0e-9);
            ph := ph + MATH_2_PI * f * 1.0e-8;
            if ph >= MATH_2_PI then
                ph := ph - MATH_2_PI;
            end if;
            if use_stair then
                k := (k + 1) mod 3;
                adc_pipe0 <= to_unsigned(60 + 50 * k, 8);
            elsif use_fm and not use_const then
                adc_pipe0 <= to_unsigned(integer(round(128.0 + 100.0 * sin(ph))), 8);
            else
                adc_pipe0 <= analog;
            end if;
        elsif rising_edge(adc_clk) then
            adc_pipe1 <= adc_pipe0;
            adc_pipe2 <= adc_pipe1;
        end if;
    end process;
    adc_out <= transport std_logic_vector(adc_pipe2) after T_ADC_OD;

    -- 74ALVC244 on the ADC module, OE active low.
    buf_oe_n <= transport adc_oe_n after T_ALVC;
    buf_data <= transport adc_out after T_ALVC;
    bus_d    <= buf_data when buf_oe_n = '0' else (others => 'Z');

    -- 74ACT244 + THS5641A on the DAC module.
    dac_in <= transport bus_d after T_ACT;
    process (dac_clk)
    begin
        if rising_edge(dac_clk) and now > 1 us then
            if is_x(dac_in) then
                fail("DAC latched an undriven or conflicting bus: " & to_string(dac_in));
            elsif not dac_in'stable(T_DAC_SU) then
                fail("DAC setup time violated");
            end if;
            dac_val   <= unsigned(to_01(dac_in));
            dac_count <= dac_count + 1;
        end if;
    end process;

    process
    begin
        wait until rising_edge(dac_clk);
        wait for T_DAC_H;
        if now > 1 us and not dac_in'stable(T_DAC_H) then
            fail("DAC hold time violated");
        end if;
    end process;

    ---------------------------------------------------------------- checks
    -- Bus turnaround, seen on the bus itself: when the ADC buffer turns off,
    -- the bus must float until the FPGA starts driving, and when it turns on
    -- the FPGA must already have let go.
    process
    begin
        wait until rising_edge(buf_oe_n);      -- ADC buffer off
        wait for 1 ps;                         -- (it releases the bus one delta later)
        if bus_d /= "ZZZZZZZZ" then
            fail("bus contention: FPGA drove D0..D7 before the ADC buffer turned off");
        end if;
    end process;

    process (buf_oe_n)
    begin
        -- the buffer drives from the next delta on, so this is the FPGA alone
        if falling_edge(buf_oe_n) and bus_d /= "ZZZZZZZZ" then
            fail("bus contention: FPGA still drove D0..D7 when the ADC buffer turned on");
        end if;
    end process;

    -- Two drivers with different values show up as 'X' on the bus.
    process (bus_d)
    begin
        for i in bus_d'range loop
            if bus_d(i) = 'X' then
                fail("bus contention on D" & integer'image(i));
                exit;
            end if;
        end loop;
    end process;

    -- DAC values: every 4th sample of the test waveform, a sine 128 +- 100
    -- sweeping 200 kHz .. 3.2 MHz. Consecutive values (25 MHz) may differ by
    -- at most the slope of the fastest sine, 100 * 2 pi * 3.2 / 25 = 80.4.
    -- The period between rising mid-scale crossings is measured so the end
    -- of the run can check that the frequency really swept.
    process (dac_count)
        variable prev : integer := -1;
        variable d    : integer;
        variable n    : natural := 0;          -- DAC samples since the last crossing
        variable seen : boolean := false;      -- one crossing seen, n is a full period
    begin
        if dac_count > 0 then
            d := to_integer(dac_val) - prev;
            if to_integer(dac_val) < 27 or to_integer(dac_val) > 229 then
                fail("DAC value out of test waveform range: " & integer'image(to_integer(dac_val)));
            elsif prev >= 0 and abs d > 82 then
                fail("DAC value jumped from " & integer'image(prev) & " to " & integer'image(to_integer(dac_val)));
            end if;
            n := n + 1;
            if prev >= 0 and prev < 128 and to_integer(dac_val) >= 128 then
                if seen then
                    if n < sine_min then sine_min <= n; end if;
                    if n > sine_max then sine_max <= n; end if;
                end if;
                seen := true;
                n := 0;
            end if;
            prev := to_integer(dac_val);
        end if;
    end process;

    -- ADC clock: forwarded 100 MHz.
    process
        variable t0 : time;
    begin
        wait until rising_edge(adc_clk);
        t0 := now;
        wait until rising_edge(adc_clk);
        if now - t0 /= T_CLK then
            fail("adc_clk period " & time'image(now - t0));
        end if;
    end process;

    -- VGA sync timing: 640x480 @ 60 Hz, negative sync pulses.
    process
        variable t_fall, t_prev : time := 0 ns;
    begin
        wait until falling_edge(vga_hs);
        t_prev := t_fall;
        t_fall := now;
        wait until rising_edge(vga_hs);
        if now - t_fall /= 96 * T_PIX then
            fail("hsync pulse " & time'image(now - t_fall));
        end if;
        if t_prev > 0 ns and t_fall - t_prev /= 800 * T_PIX then
            fail("hsync period " & time'image(t_fall - t_prev));
        end if;
    end process;

    process
        variable t_fall, t_prev : time := 0 ns;
    begin
        wait until falling_edge(vga_vs);
        t_prev := t_fall;
        t_fall := now;
        wait until rising_edge(vga_vs);
        if now - t_fall /= 2 * 800 * T_PIX then
            fail("vsync pulse " & time'image(now - t_fall));
        end if;
        if t_prev > 0 ns and t_fall - t_prev /= 525 * 800 * T_PIX then
            fail("vsync period " & time'image(t_fall - t_prev));
        end if;
        frames <= frames + 1;
    end process;

    -- Pixel sampling clock: the VGA outputs change at most once per 40 ns, on
    -- a rising edge of CLK100MHz, so sampling on every 4th falling edge sees
    -- each pixel exactly once, half a 100 MHz cycle after it changed.
    process (clk100)
        variable n : natural range 0 to 3 := 0;
    begin
        if falling_edge(clk100) then
            n := (n + 1) mod 4;
            if n = 0 then
                pix_clk <= '1';
            elsif n = 2 then
                pix_clk <= '0';
            end if;
        end if;
    end process;

    -- Pixel statistics per frame.
    process (pix_clk, vga_vs)
        variable tr, wh, hl : natural := 0;
        variable y, y_min, y_max : integer := 0;
        variable hs_q, vs_q : std_logic := '1';
    begin
        if rising_edge(pix_clk) then
            -- screen row, from the sync pulses as in the VGA monitor below
            if vs_q = '0' and vga_vs = '1' then
                y := -33;
            end if;
            if hs_q = '0' and vga_hs = '1' then
                y := y + 1;
            end if;
            hs_q := vga_hs;
            vs_q := vga_vs;
            if vga_r = "000" and vga_g = "111" and vga_b = "000" then
                tr := tr + 1;
                if y < y_min then y_min := y; end if;
                if y > y_max then y_max := y; end if;
            elsif vga_r = "111" and vga_g = "111" and vga_b = "111" then
                wh := wh + 1;
            elsif vga_r = "111" and vga_g = "111" and vga_b = "000" then
                hl := hl + 1;
            end if;
        end if;
        if falling_edge(vga_vs) then
            trace_px   <= tr;
            white_px   <= wh;
            row_min    <= y_min;
            row_max    <= y_max;
            held_px    <= hl;
            held_total <= held_total + hl;
            tr := 0;
            wh := 0;
            y_min := 1000;
            y_max := -1000;
            hl := 0;
        end if;
    end process;

    -- VGA monitor: rebuilds the picture from the sync pulses only, like a
    -- screen would, and streams it to VGA_OUT.
    g_vga_out : if VGA_OUT'length > 0 generate
    begin
        process (pix_clk)
            type char_file is file of character;
            file f : char_file open write_mode is VGA_OUT;
            variable x, y : integer := -1000;
            variable hs_q, vs_q : std_logic := '1';
            variable line : string(1 to 2 + 3 * 640);
        begin
            if rising_edge(pix_clk) then
                if vs_q = '0' and vga_vs = '1' then
                    y := -33;                   -- 33 back-porch lines after vsync
                end if;
                if hs_q = '0' and vga_hs = '1' then
                    x := -48;                   -- 48 back-porch pixels after hsync
                    y := y + 1;
                else
                    x := x + 1;
                end if;
                hs_q := vga_hs;
                vs_q := vga_vs;
                if x >= 0 and x < 640 and y >= 0 and y < 480 then
                    line(3 + 3 * x) := character'val(to_integer(unsigned(to_01(vga_r))));
                    line(4 + 3 * x) := character'val(to_integer(unsigned(to_01(vga_g))));
                    line(5 + 3 * x) := character'val(to_integer(unsigned(to_01(vga_b))));
                    if x = 639 then
                        line(1) := character'val(y / 256);
                        line(2) := character'val(y mod 256);
                        for i in line'range loop
                            write(f, line(i));
                        end loop;
                        flush(f);
                    end if;
                end if;
            end if;
        end process;
    end generate;

    ---------------------------------------------------------------- stimulus
    stim : process
        constant T_LOCK : time := 2**LOCKOUT * T_PIX;

        -- A press with contact bounce on both edges.
        procedure press(signal b : out std_logic) is
        begin
            for i in 1 to 3 loop
                b <= '0'; wait for 300 ns;
                b <= '1'; wait for 200 ns;
            end loop;
            b <= '0';
            wait for 2 * T_LOCK;
            for i in 1 to 3 loop
                b <= '1'; wait for 300 ns;
                b <= '0'; wait for 200 ns;
            end loop;
            b <= '1';
            wait for 2 * T_LOCK;
        end procedure;

        -- Held long enough to switch the capture edge.
        procedure long_press(signal b : out std_logic) is
        begin
            for i in 1 to 3 loop
                b <= '0'; wait for 300 ns;
                b <= '1'; wait for 200 ns;
            end loop;
            b <= '0';
            wait for 2**LONG * T_PIX + 2 * T_LOCK;
            b <= '1';
            wait for 2 * T_LOCK;
        end procedure;

        procedure wait_frames(n : natural) is
            variable f : natural;
        begin
            f := frames;
            wait until frames = f + n;
        end procedure;

        procedure check(cond : boolean; msg : string) is
        begin
            if not cond then
                fail(msg);
            end if;
        end procedure;

        -- Trace pixels in a frame of the staircase at the fastest timebase.
        -- The capture starts with the sample after the trigger (110 -> 160
        -- crosses 128), so the columns show 60, 110, 160, 60 ... Each column
        -- is a vertical segment from the previous sample's row to its own,
        -- one pixel longer at both ends (see top.vhd).
        impure function stair_pixels return natural is
            variable y, y_prev, n : natural := 0;
        begin
            for x in 0 to 639 loop
                y := 479 - (15 * (60 + 50 * (x mod 3))) / 8;
                if x = 0 then
                    n := n + 3;
                else
                    n := n + abs (y - y_prev) + 3;
                end if;
                y_prev := y;
            end loop;
            return n;
        end function;

        -- Wait up to n frames for a frame with exactly the staircase's pixels.
        procedure check_stair(n : positive) is
            variable got : natural;
        begin
            for i in 1 to n loop
                wait_frames(1);
                got := trace_px;
                exit when got = stair_pixels;
            end loop;
            report "staircase: " & integer'image(got) & " trace pixels, expected "
                & integer'image(stair_pixels);
            check(got = stair_pixels, "staircase: " & integer'image(got) & " trace pixels, expected "
                & integer'image(stair_pixels) & " (samples lost, repeated or out of order)");
        end procedure;

        -- Wait up to n frames for a frame whose green trace lies between rows
        -- lo_max .. hi_min at least and within lo_min .. hi_max (row 239 is
        -- mid-scale, smaller rows are higher on screen).
        procedure check_rows(msg : string; top_lo, top_hi, bot_lo, bot_hi : integer; n : positive) is
        begin
            for i in 1 to n loop
                wait_frames(1);
                exit when row_min >= top_lo and row_min <= top_hi and row_max >= bot_lo and row_max <= bot_hi;
            end loop;
            report msg & ": trace rows " & integer'image(row_min) & " .. " & integer'image(row_max);
            check(row_min >= top_lo and row_min <= top_hi and row_max >= bot_lo and row_max <= bot_hi,
                msg & ": trace rows " & integer'image(row_min) & " .. " & integer'image(row_max)
                & ", expected top in " & integer'image(top_lo) & " .. " & integer'image(top_hi)
                & ", bottom in " & integer'image(bot_lo) & " .. " & integer'image(bot_hi));
        end procedure;
    begin
        report "tb_top: USE_ADC=" & integer'image(USE_ADC) & " USE_DAC=" & integer'image(USE_DAC)
            & " USE_DEMOD=" & integer'image(USE_DEMOD) & " ADC_RISE=" & integer'image(ADC_RISE);

        -- 1. Power-up: two frames so a capture is on screen.
        wait_frames(2);
        report "frame " & integer'image(frames) & ": trace pixels " & integer'image(trace_px);
        check(trace_px >= 640, "fewer than 640 trace pixels in a frame: " & integer'image(trace_px));
        check(led2 = '1', "LED2 (run) should be on after power-up");
        if USE_DEMOD = 0 then
            check(led1 = '1', "LED1 (triggered) should be on: the input crosses mid-scale");
        else
            check(white_px = 240, "channel bar should show 29.600 MHz (10 blocks, 240 px), has "
                & integer'image(white_px) & " px");
        end if;
        if USE_DAC /= 0 then
            check(dac_count > 100000, "DAC was not updated");
        else
            check(dac_count = 0, "dac_clk toggled with USE_DAC = 0");
        end if;

        -- 2. BUT2: hold, then run again.
        press(but2);
        check(led2 = '0', "LED2 should turn off on hold");
        if USE_DEMOD = 0 then
            wait for 8 ms;                     -- half a frame of yellow trace
        else
            wait for 17 ms;                    -- a whole frame: the trace can be flat
        end if;
        press(but2);
        check(led2 = '1', "LED2 should turn back on");

        -- 3. BUT1: step through all 16 timebases (100 MS/s / 1 .. 32768) and
        --    back to the first; the scope must keep running.
        for i in 1 to 16 loop
            press(but1);
        end loop;
        check(led2 = '1', "LED2 changed while pressing BUT1");

        -- 4. Long BUT1 press: next tuning frequency; the timebase must stay.
        if USE_DEMOD = 0 then
            -- Input shown directly: the staircase checks every ADC sample, before
            -- and after the long press (which must not change the timebase).
            if USE_ADC /= 0 and USE_DAC = 0 then
                use_stair <= true;
                check_stair(3);
            end if;
            long_press(but1);
            if USE_ADC /= 0 and USE_DAC = 0 then
                check_stair(3);
                use_stair <= false;
            end if;
        else
            -- FM receiver: next channel, 29.610 MHz, where the FM input is.
            -- One capture (640 samples at 20 kS/s) takes 32 ms, about two
            -- frames, so each check waits up to 6 frames.
            if USE_ADC /= 0 and USE_DAC = 0 then
                use_fm <= true;
            end if;
            long_press(but1);
            wait_frames(2);
            check(white_px = 264, "channel bar should show 29.610 MHz (11 blocks, 264 px), has "
                & integer'image(white_px) & " px");
            if USE_ADC /= 0 and USE_DAC = 0 then
                -- unmodulated carrier on the channel: flat at mid-screen
                check_rows("FM carrier at 29.610 MHz", 225, 245, 233, 255, 6);
                -- 1 kHz higher: flat, above mid-screen
                fm_fc <= 29_611_000;
                check_rows("FM carrier at 29.611 MHz", 140, 205, 150, 215, 6);
                -- 1 kHz tone, +-2.5 kHz: swings across most of the screen
                fm_fc  <= 29_610_000;
                fm_dev <= 2_500;
                check_rows("FM 1 kHz tone, +-2.5 kHz", 0, 140, 340, 479, 6);
                check(led1 = '1', "LED1 should be on: the demodulated tone crosses mid-scale");
            end if;
        end if;
        check(led2 = '1', "LED2 changed while long-pressing BUT1");

        -- 5. Auto-trigger: a flat input never crosses mid-scale, so once the
        --    current capture has been shown the next one is auto-triggered.
        --    (USE_ADC = 0 shows the internal waveform, which always crosses.
        --    With the FM receiver shown, only the FM tone input is known to
        --    cross mid-scale, so this needs USE_ADC = 1, USE_DAC = 0.)
        if USE_ADC /= 0 and (USE_DEMOD = 0 or USE_DAC = 0) then
            use_const <= true;
            wait until led1 = '0' for 2 * 525 * 800 * T_PIX;
            check(led1 = '0', "LED1 should turn off when only auto-triggering");
            use_const <= false;
            wait until led1 = '1' for 2 * 525 * 800 * T_PIX;
            check(led1 = '1', "LED1 should turn back on with a crossing input");
            wait for 1 ms;
        end if;

        -- Summary (pixel counts are totalled at the end of each frame)
        if held_total = 0 then
            wait_frames(1);
        end if;
        check(held_total > 0, "no yellow (held) trace pixels seen");
        wait for 1 us;
        if USE_DAC /= 0 then
            report "DAC updates: " & integer'image(dac_count) & ", test sine period "
                & integer'image(sine_min) & " .. " & integer'image(sine_max) & " samples ("
                & integer'image(25000 / sine_max) & " .. " & integer'image(25000 / sine_min) & " kHz)";
            -- 3.2 MHz = 7.8 samples, 200 kHz = 125 samples
            check(sine_min <= 9, "test sine never reached ~3.2 MHz: shortest period "
                & integer'image(sine_min) & " samples");
            check(sine_max >= 110, "test sine never got down to ~200 kHz: longest period "
                & integer'image(sine_max) & " samples");
        end if;
        if errors.value = 0 then
            report "tb_top: PASS (" & integer'image(frames) & " frames, " & time'image(now) & ")";
        else
            report "tb_top: FAIL, " & integer'image(errors.value) & " error(s)" severity failure;
        end if;
        done <= true;
        wait;
    end process;
end architecture;
