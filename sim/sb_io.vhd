-- Simulation model of the iCE40 SB_IO cell (simulation only, not synthesized).
-- Follows yosys' ice40 cells_sim.v for the modes used here: registered or
-- DDR inputs, plain / registered / DDR outputs, plain or registered tristate.
library ieee;
use ieee.std_logic_1164.all;

entity SB_IO is
    generic (
        PIN_TYPE    : std_logic_vector(5 downto 0) := "000000";
        PULLUP      : std_logic := '0';
        NEG_TRIGGER : std_logic := '0'
    );
    port (
        PACKAGE_PIN   : inout std_logic;
        CLOCK_ENABLE  : in    std_logic := '1';
        INPUT_CLK     : in    std_logic := '0';
        OUTPUT_CLK    : in    std_logic := '0';
        OUTPUT_ENABLE : in    std_logic := '0';
        D_OUT_0       : in    std_logic := '0';
        D_OUT_1       : in    std_logic := '0';
        D_IN_0        : out   std_logic;
        D_IN_1        : out   std_logic
    );
end entity;

architecture sim of SB_IO is
    signal iclk, oclk : std_logic;
    signal oclk_d     : std_logic;    -- one delta later, so DDR muxing does not glitch
    signal din_q_0, din_q_1   : std_logic := '0';
    signal dout_q_0, dout_q_1 : std_logic := '0';
    signal outena_q : std_logic := '0';
    signal dout     : std_logic;
    signal drive    : std_logic;     -- '1' while the cell drives the pin
begin
    iclk <= INPUT_CLK  xor NEG_TRIGGER;
    oclk <= OUTPUT_CLK xor NEG_TRIGGER;
    oclk_d <= oclk;

    process (iclk)
    begin
        if rising_edge(iclk) and CLOCK_ENABLE /= '0' then
            din_q_0 <= PACKAGE_PIN;
        elsif falling_edge(iclk) and CLOCK_ENABLE /= '0' then
            din_q_1 <= PACKAGE_PIN;
        end if;
    end process;

    process (oclk)
    begin
        if rising_edge(oclk) and CLOCK_ENABLE /= '0' then
            dout_q_0 <= D_OUT_0;
            outena_q <= OUTPUT_ENABLE;
        elsif falling_edge(oclk) and CLOCK_ENABLE /= '0' then
            dout_q_1 <= D_OUT_1;
        end if;
    end process;

    D_IN_0 <= PACKAGE_PIN when PIN_TYPE(0) = '1' else din_q_0;
    D_IN_1 <= din_q_1;

    dout <= (not dout_q_0) when PIN_TYPE(3 downto 2) = "11" else
            D_OUT_0        when PIN_TYPE(3 downto 2) = "10" else
            dout_q_0       when PIN_TYPE(2) = '1' or oclk_d = '1' else
            dout_q_1;

    with PIN_TYPE(5 downto 4) select drive <=
        '1'           when "01",
        OUTPUT_ENABLE when "10",
        outena_q      when "11",
        '0'           when others;

    PACKAGE_PIN <= dout when drive = '1' else
                   'H'  when PULLUP = '1' else
                   'Z';
end architecture;
