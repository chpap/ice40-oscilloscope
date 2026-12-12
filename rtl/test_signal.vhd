-- Internal test waveform (select with the USE_ADC=0 generic on top; with
-- USE_DAC=1 it also goes to the iCE40-DAC).
--
-- A pure sine, 8-bit unsigned (128 +- 100), one sample per 100 MHz clock,
-- whose frequency sweeps up and down continuously between F_LO and F_HI.
--
--   Phase accumulator: 24 bits, f = inc * 100 MHz / 2^24 (~6 Hz steps).
--   Sine table:        1024 x 8 bits, full period, in block RAM (registered read).
--   Sweep:             every 2^SWEEP_BITS clocks inc grows (or shrinks) by
--                      inc / 4096, so the sweep is exponential: the same time
--                      is spent in each octave.
--
-- Default range 200 kHz .. 3.2 MHz (4 octaves): at the fastest timebase the
-- 640-sample screen (6.4 us) shows from 1.3 to 20 periods. With
-- SWEEP_BITS = 14 one sweep up takes ~1.9 s, so a full up/down cycle is ~3.7 s.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

entity test_signal is
    generic (
        SWEEP_BITS : positive := 14;         -- 2^14 clocks per sweep step = 164 us (>= 2)
        INC_LO     : natural := 33554;       -- 200 kHz  (inc = f * 2^24 / 100 MHz)
        INC_HI     : natural := 536871       -- 3.2 MHz
    );
    port (
        clk    : in  std_logic;
        sample : out unsigned(7 downto 0)
    );
end entity;

architecture rtl of test_signal is
    constant AMPL : real := 100.0;

    type rom_t is array (0 to 1023) of unsigned(7 downto 0);
    function sine_table return rom_t is
        variable t : rom_t;
    begin
        for i in t'range loop
            t(i) := to_unsigned(integer(round(128.0 + AMPL * sin(MATH_2_PI * real(i) / 1024.0))), 8);
        end loop;
        return t;
    end function;
    constant SINE : rom_t := sine_table;

    -- inc with 8 fractional bits, so inc / 4096 does not round to 0
    constant FRAC  : natural := 8;
    constant LO    : unsigned(27 downto 0) := shift_left(to_unsigned(INC_LO, 28), FRAC);
    constant HI    : unsigned(27 downto 0) := shift_left(to_unsigned(INC_HI, 28), FRAC);

    signal phase    : unsigned(23 downto 0) := (others => '0');
    signal inc      : unsigned(27 downto 0) := LO;
    signal inc_up, inc_dn : unsigned(27 downto 0) := LO;
    signal at_hi, at_lo   : std_logic := '0';
    signal up       : std_logic := '1';
    signal step_cnt : unsigned(SWEEP_BITS downto 0) := (others => '0');
    signal step     : std_logic := '0';
    signal samp     : unsigned(7 downto 0) := to_unsigned(128, 8);
begin
    process (clk)
    begin
        if rising_edge(clk) then
            -- sweep. inc only changes once per step, so the next values and
            -- the limit checks are computed a cycle ahead (shorter paths).
            step_cnt <= ('0' & step_cnt(SWEEP_BITS - 1 downto 0)) + 1;
            step     <= step_cnt(SWEEP_BITS);
            inc_up   <= inc + shift_right(inc, 12);
            inc_dn   <= inc - shift_right(inc, 12);
            at_hi    <= '1' when inc >= HI else '0';
            at_lo    <= '1' when inc <= LO else '0';
            if step = '1' then
                if up = '1' then
                    if at_hi = '1' then
                        up <= '0';
                    else
                        inc <= inc_up;
                    end if;
                else
                    if at_lo = '1' then
                        up <= '1';
                    else
                        inc <= inc_dn;
                    end if;
                end if;
            end if;

            -- oscillator
            phase  <= phase + inc(27 downto FRAC);
            samp   <= SINE(to_integer(phase(23 downto 14)));
        end if;
    end process;
    sample <= samp;
end architecture;
