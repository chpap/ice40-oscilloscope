-- iCE40 primitives used by the design.
--
-- SB_IO is left unbound for synthesis: GHDL passes it to yosys, which maps it
-- to the hard IO cell. For simulation, sim/sb_io.vhd provides a model.
-- PACKAGE_PIN is inout here (as in the real cell); a pin that is only an output
-- or only an input is connected through a local signal.
library ieee;
use ieee.std_logic_1164.all;

package ice40_pkg is
    component SB_IO is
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
    end component;
end package;
