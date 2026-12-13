-- Synchronise and debounce an active-low push button; emits a one-cycle pulse on
-- press and gives the debounced level (held).
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity button is
    generic (
        LOCKOUT_BITS : positive := 18     -- 2^18 / 25 MHz ~ 10 ms
    );
    port (
        clk     : in  std_logic;
        btn_n   : in  std_logic;
        pressed : out std_logic;
        held    : out std_logic           -- '1' while the button is down (debounced)
    );
end entity;

architecture rtl of button is
    signal sync  : std_logic_vector(1 downto 0) := "11";
    signal state : std_logic := '0';                         -- '1' = held down
    signal lock  : unsigned(LOCKOUT_BITS-1 downto 0) := (others => '0');
    signal press : std_logic := '0';
begin
    process (clk)
    begin
        if rising_edge(clk) then
            sync    <= sync(0) & btn_n;
            press   <= '0';
            if lock /= 0 then
                lock <= lock + 1;
            elsif state /= not sync(1) then
                state <= not sync(1);
                lock  <= to_unsigned(1, LOCKOUT_BITS);
                if sync(1) = '0' then
                    press <= '1';
                end if;
            end if;
        end if;
    end process;
    pressed <= press;
    held    <= state;
end architecture;
