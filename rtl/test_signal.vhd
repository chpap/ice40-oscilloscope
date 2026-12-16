-- Internal test waveform (select with the USE_ADC=0 generic on top; with
-- USE_DAC=1 it also goes to the iCE40-DAC).
--
-- An FM signal for the receiver: a sine carrier at F_CARRIER_HZ, frequency
-- modulated by a sine tone of F_TONE_HZ with a peak deviation of DEV_HZ.
-- 8-bit unsigned (128 +- 100), one sample per 100 MHz clock.
--
--   Carrier: 32-bit phase accumulator, f = inc * 100 MHz / 2^32 (23 mHz
--            steps); its top 10 bits address a 1024 x 8 sine table in
--            block RAM (registered read).
--   Tone:    a second 32-bit phase accumulator; its top 8 bits address a
--            256-entry table that holds DEV_HZ * sin() directly as a
--            tuning-word offset, so no multiplier is needed. The offset is
--            added to the carrier's tuning word every clock.
--
-- Default: 29.6 MHz carrier (the receiver's start channel), 1 kHz tone,
-- +-2.5 kHz deviation (narrowband FM). 29.6 MHz is below 50 MHz, so at
-- 100 MS/s it is a plain (if coarse: ~3.4 samples per period) sine. The DAC
-- is only updated at 25 MS/s, so there the carrier aliases to 4.6 MHz.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

entity test_signal is
    generic (
        F_CARRIER_HZ : natural := 29_600_000;   -- < 50 MHz
        F_TONE_HZ    : natural := 1_000;
        DEV_HZ       : natural := 2_500         -- peak deviation, < 1 MHz
    );
    port (
        clk    : in  std_logic;
        sample : out unsigned(7 downto 0)
    );
end entity;

architecture rtl of test_signal is
    constant AMPL : real := 100.0;

    -- tuning word = f * 2^32 / 100 MHz
    function tw(f : real) return integer is
    begin
        return integer(round(f * 2.0**32 / 1.0e8));
    end function;
    constant CARRIER_INC : unsigned(31 downto 0) := to_unsigned(tw(real(F_CARRIER_HZ)), 32);
    constant TONE_INC    : unsigned(31 downto 0) := to_unsigned(tw(real(F_TONE_HZ)), 32);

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

    -- deviation table: tuning-word offset DEV_HZ * sin(), 24-bit signed
    type dev_t is array (0 to 255) of signed(23 downto 0);
    function dev_table return dev_t is
        variable t : dev_t;
    begin
        for i in t'range loop
            t(i) := to_signed(integer(round(real(tw(real(DEV_HZ)))
                                            * sin(MATH_2_PI * real(i) / 256.0))), 24);
        end loop;
        return t;
    end function;
    constant DEV : dev_t := dev_table;

    signal tone_ph : unsigned(31 downto 0) := (others => '0');
    signal dev_q, dev_r : signed(23 downto 0) := (others => '0');
    signal inc     : unsigned(31 downto 0) := CARRIER_INC;
    signal phase   : unsigned(31 downto 0) := (others => '0');
    signal samp    : unsigned(7 downto 0) := to_unsigned(128, 8);
begin
    process (clk)
    begin
        if rising_edge(clk) then
            -- modulation (each step registered: the tone changes slowly)
            tone_ph <= tone_ph + TONE_INC;
            dev_q   <= DEV(to_integer(tone_ph(31 downto 24)));   -- block RAM read
            dev_r   <= dev_q;              -- keeps the RAM output off the adder path
            inc     <= unsigned(signed(CARRIER_INC) + resize(dev_r, 32));

            -- carrier
            phase <= phase + inc;
            samp  <= SINE(to_integer(phase(31 downto 22)));
        end if;
    end process;
    sample <= samp;
end architecture;
