-- Internal test waveform (select with the USE_ADC=0 generic on top).
-- Triangle with a small square wave on top, 8-bit unsigned, one sample per clock.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity test_signal is
    generic (
        INC_TRI : natural := 77;     -- ~117 kHz at 100 MHz
        INC_SQ  : natural := 615     -- ~938 kHz ripple
    );
    port (
        clk    : in  std_logic;
        sample : out unsigned(7 downto 0)
    );
end entity;

architecture rtl of test_signal is
    signal phase  : unsigned(15 downto 0) := (others => '0');
    signal phase2 : unsigned(15 downto 0) := (others => '0');
    signal tri_w  : unsigned(7 downto 0);
begin
    tri_w <= not phase(14 downto 7) when phase(15) = '1' else phase(14 downto 7);

    process (clk)
    begin
        if rising_edge(clk) then
            phase  <= phase  + INC_TRI;
            phase2 <= phase2 + INC_SQ;
            if phase2(15) = '1' then
                sample <= ('0' & tri_w(7 downto 1)) + 48 + 24;
            else
                sample <= ('0' & tri_w(7 downto 1)) + 48;
            end if;
        end if;
    end process;
end architecture;
