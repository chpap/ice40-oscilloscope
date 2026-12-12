-- Interface to the ADC08100 on the Olimex iCE40-ADC module (34-pin EVB bus).
--
-- * The FPGA forwards its clock to the ADC through a DDR output cell, so the
--   ADC clock has a fixed phase relative to clk.
-- * ADC08100: samples on CLK falling edge, data valid tOD = 5.9 ns typ /
--   8.5 ns max after CLK rising edge, hold 4.4 ns, 2.5 cycles latency.
--   The module adds a 74ALVC244 buffer (~1-3 ns).
--   At 100 MHz the data is stable around the FPGA's *falling* edge, so the
--   input cells capture on negedge by default (SAMPLE_NEGEDGE = true). If the
--   trace shows sparkle/bit errors on hardware, flip this generic.
-- * The module's 74ALVC244 output enable (SEL1 jumper, bus pin 23) is active
--   low; it is driven low here so the module drives the data bus.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity adc08100 is
    generic (
        SAMPLE_NEGEDGE : boolean := true
    );
    port (
        clk      : in  std_logic;              -- 20..100 MHz
        adc_clk  : out std_logic;              -- to ADC_CLK pin
        adc_oe_n : out std_logic;              -- to SEL1/OE pin
        adc_d    : in  std_logic_vector(7 downto 0);  -- from ADC_D[7:0] pins
        sample   : out unsigned(7 downto 0)    -- straight binary, registered on clk rising edge
    );
end entity;

architecture rtl of adc08100 is
    -- SB_IO is an iCE40 primitive: it is left unbound here and yosys maps it to
    -- the hard IO cell. Its PACKAGE_PIN is inout; each block below declares it
    -- with the direction it is used in, so it can connect to a plain in/out port.
    function neg_trigger return std_logic is
    begin
        if SAMPLE_NEGEDGE then return '1'; else return '0'; end if;
    end function;

    signal d_io : std_logic_vector(7 downto 0);
begin
    adc_oe_n <= '0';

    -- Clock forwarding: pin = 1 in the first half of clk, 0 in the second.
    g_clk : block
        component SB_IO is
            generic (PIN_TYPE : std_logic_vector(5 downto 0));
            port (
                PACKAGE_PIN  : out std_logic;
                OUTPUT_CLK   : in  std_logic;
                CLOCK_ENABLE : in  std_logic;
                D_OUT_0      : in  std_logic;
                D_OUT_1      : in  std_logic
            );
        end component;
    begin
        u_clk_io : SB_IO
            generic map (PIN_TYPE => "010001")     -- DDR output, plain input (unused)
            port map (
                PACKAGE_PIN  => adc_clk,
                OUTPUT_CLK   => clk,
                CLOCK_ENABLE => '1',
                D_OUT_0      => '1',
                D_OUT_1      => '0'
            );
    end block;

    -- Data capture in the IO cells.
    g_d : block
        component SB_IO is
            generic (
                PIN_TYPE    : std_logic_vector(5 downto 0);
                NEG_TRIGGER : std_logic
            );
            port (
                PACKAGE_PIN  : in  std_logic;
                INPUT_CLK    : in  std_logic;
                CLOCK_ENABLE : in  std_logic;
                D_IN_0       : out std_logic
            );
        end component;
    begin
        g_bit : for i in 0 to 7 generate
            u_d_io : SB_IO
                generic map (
                    PIN_TYPE    => "000000",       -- no output, registered input
                    NEG_TRIGGER => neg_trigger
                )
                port map (
                    PACKAGE_PIN  => adc_d(i),
                    INPUT_CLK    => clk,
                    CLOCK_ENABLE => '1',
                    D_IN_0       => d_io(i)
                );
        end generate;
    end block;

    process (clk)
    begin
        if rising_edge(clk) then
            sample <= unsigned(d_io);
        end if;
    end process;
end architecture;
