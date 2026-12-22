-- Shared 8-bit bus on the EVB's 34-pin connector: Olimex iCE40-ADC (ADC08100)
-- and iCE40-DAC (THS5641A) both use D0..D7 = bus pins 5..19.
--
-- ADC08100 (iCE40-ADC): clocked at 100 MHz, forwarded through a DDR output
--   cell. Output tOD = 5.9 ns typ / 8.5 ns max after CLK rising edge, plus the
--   module's 74ALVC244 buffer. The data pins are registered DDR inputs, so
--   every pin is captured on both edges of the 100 MHz clock (D_IN_0 on the
--   rising edge, D_IN_1 on the falling edge) and both captures reach the
--   fabric. The ADC08100 gives one sample per ADC_CLK, so both captures hold
--   the same sample, 5 ns apart; edge_rise picks the one that is used (top's
--   ADC_RISE generic, `make ADC_RISE=1`). The falling edge is the default:
--   that is where the ADC's output is stable on paper, while the rising edge
--   is near the point where it changes.
--   The buffer's OE (SEL1, bus pin 23) is active low.
-- THS5641A (iCE40-DAC): latches data on the rising edge of DAC_CLK (bus pin 31
--   via CLK_E1), tsu = th = 1 ns, clock high >= 4 ns. MODE is strapped low on
--   the module, so the input is straight binary. Data passes a 74ACT244
--   (always enabled, ~5..9 ns).
--
-- With USE_DAC = true each 25 MHz period (4 cycles of clk, phase 0..3) is
-- shared, in half-cycles of 5 ns:
--
--   phase        0         1         2         3
--   half       a    b    a    b    a    b    a    b
--   adc_oe_n   0    1    1    1    1    1    1    0     ADC buffer on / High-Z
--   bus drive  -    -    D    D    D    D    -    -     FPGA drives dac_data
--   dac_clk    0    0    0    0    0    1    1    1     DAC latches mid phase 2
--   capture    ^    ^                                   ADC sample: rising edge (edge_rise = 1)
--                                                       or falling edge (default)
--
-- so in such a period the ADC is read once (sample is held in between) and
-- the DAC is updated once.
--
-- The turnaround only happens in periods where a DAC update was asked for
-- (dac_req, held until the next period starts). Tie dac_req to '1' for an
-- update every period (ADC at 25 MS/s); pulse it for a slow DAC signal such
-- as the 20 kS/s FM receiver output, and the ADC is read on every clock
-- except in the 3 clocks of each turnaround, which repeat the last sample.
-- Periods without a turnaround behave as USE_DAC = false. Bus drive and data are registered in the
-- IO cells, so the FPGA starts driving half a cycle after the ADC buffer is
-- switched off (1a vs 0b) and releases the bus half a cycle before it is
-- switched back on (3a vs 3b). Data reaches the DAC ~15 ns before DAC_CLK
-- rises (minus the 74ACT244 delay) and is held 5 ns after.
-- The rising-edge capture (0a) comes 5 ns after the ADC buffer is switched on,
-- so the OE pin delay plus the buffer's enable time must stay under 5 ns. The
-- falling-edge one (0b) comes as the buffer is switched off, and relies on the
-- OE pin delay plus the buffer's disable time to keep the data on the bus.
-- With USE_DAC = false the ADC buffer is always on and sampled every clk, on
-- either edge.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.ice40_pkg.all;

entity adc_dac_bus is
    generic (
        USE_DAC  : boolean := true
    );
    port (
        clk      : in    std_logic;              -- 100 MHz
        phase    : in    unsigned(1 downto 0);   -- position in the 25 MHz period
        bus_d    : inout std_logic_vector(7 downto 0);  -- D0..D7 pins
        adc_clk  : out   std_logic;              -- to ADC_CLK pin
        adc_oe_n : out   std_logic;              -- to ADC buffer OE pin
        dac_clk  : out   std_logic;              -- to DAC_CLK pin
        dac_data : in    unsigned(7 downto 0);   -- value for the DAC (clk domain)
        dac_req  : in    std_logic;              -- '1': write dac_data in the next 25 MHz period
        edge_rise : in   std_logic;              -- '1': use the rising-edge capture, '0': falling
        sample   : out   unsigned(7 downto 0)    -- ADC value, straight binary
    );
end entity;

architecture rtl of adc_dac_bus is
    signal nphase : unsigned(1 downto 0);
    -- DDR pins: _0 is shown in the first half of the next cycle, _1 in the
    -- second half of the current one (see the SB_IO DDR output timing).
    signal oe_n_0, oe_n_1, dclk_0, dclk_1 : std_logic;
    signal clk_pin, oe_pin, dclk_pin : std_logic;
    signal drive    : std_logic;
    signal started  : std_logic := '0';      -- ADC buffer has been off for a full cycle
    signal pend     : std_logic := '0';      -- DAC update asked for, not yet started
    signal turn     : std_logic := '0';      -- this 25 MHz period is a DAC turnaround
    signal dac_on   : boolean;               -- USE_DAC and turn
    signal dout     : std_logic_vector(7 downto 0) := (others => '0');
    signal d_rise, d_fall : std_logic_vector(7 downto 0);   -- captures, both edges
    signal sample_r : unsigned(7 downto 0) := (others => '0');
begin
    nphase <= phase + 1;
    dac_on <= USE_DAC and turn = '1';

    oe_n_0 <= '0' when not dac_on or nphase = 0 else '1';
    oe_n_1 <= '0' when not dac_on or phase = 3  else '1';
    dclk_0 <= '1' when dac_on and nphase = 3 else '0';
    dclk_1 <= '1' when dac_on and (phase = 2 or phase = 3) else '0';

    -- Value for the DAC, held through phases 1 and 2. turn changes only at
    -- the start of a period (phase 3 -> 0), so it is steady through it.
    process (clk)
    begin
        if rising_edge(clk) then
            if nphase = 0 then
                dout <= std_logic_vector(dac_data);
                turn <= pend or dac_req;
                pend <= '0';
            elsif dac_req = '1' then
                pend <= '1';
            end if;
            -- The IO registers power up as 0 (ADC buffer on), so do not
            -- drive the bus until one full turnaround has switched it off.
            if phase = 3 and turn = '1' then
                started <= '1';
            end if;
        end if;
    end process;
    -- Bus drive enable for the next cycle (registered in the IO cell).
    drive <= '1' when dac_on and started = '1' and (nphase = 1 or nphase = 2) else '0';

    -- ADC clock forwarding: high in the first half of clk, low in the second.
    u_clk_io : SB_IO
        generic map (PIN_TYPE => "010001")         -- DDR output
        port map (PACKAGE_PIN => clk_pin, OUTPUT_CLK => clk, D_OUT_0 => '1', D_OUT_1 => '0');
    adc_clk <= clk_pin;

    u_oe_io : SB_IO
        generic map (PIN_TYPE => "010001")         -- DDR output
        port map (PACKAGE_PIN => oe_pin, OUTPUT_CLK => clk, D_OUT_0 => oe_n_0, D_OUT_1 => oe_n_1);
    adc_oe_n <= oe_pin;

    u_dclk_io : SB_IO
        generic map (PIN_TYPE => "010001")         -- DDR output
        port map (PACKAGE_PIN => dclk_pin, OUTPUT_CLK => clk, D_OUT_0 => dclk_0, D_OUT_1 => dclk_1);
    dac_clk <= dclk_pin;

    -- Data pins: output and output enable registered on the rising edge in
    -- the IO cell, input registered on both edges (DDR input): D_IN_0 is
    -- captured on the rising edge, D_IN_1 on the falling edge. At a rising
    -- edge the fabric reads the D_IN_0 capture from one cycle earlier and the
    -- D_IN_1 capture from half a cycle earlier, so both show the same ADC
    -- sample.
    g_d : for i in 0 to 7 generate
        u_d_io : SB_IO
            generic map (PIN_TYPE => "110100")      -- registered tristate output, registered DDR input
            port map (
                PACKAGE_PIN   => bus_d(i),
                INPUT_CLK     => clk,
                OUTPUT_CLK    => clk,
                OUTPUT_ENABLE => drive,
                D_OUT_0       => dout(i),
                D_IN_0        => d_rise(i),
                D_IN_1        => d_fall(i)
            );
    end generate;
    -- In a turnaround period only the captures in phase 0 see the ADC: the
    -- rising edge at the start of phase 0 (0a) and the falling edge in its
    -- middle (0b).
    process (clk)
    begin
        if rising_edge(clk) then
            if not dac_on or phase = 0 then
                if edge_rise = '1' then
                    sample_r <= unsigned(d_rise);
                else
                    sample_r <= unsigned(d_fall);
                end if;
            end if;
        end if;
    end process;
    sample <= sample_r;
end architecture;
