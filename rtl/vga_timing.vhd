-- 640x480 @ 60 Hz VGA timing, 25 MHz pixel clock.
-- Parameters match the Olimex ice40-io-video demo (and the DE10-Lite reference).
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity vga_timing is
    generic (
        H_PIXELS : natural := 640; H_FP : natural := 16; H_PULSE : natural := 96; H_BP : natural := 48;
        H_POL    : std_logic := '0';
        V_PIXELS : natural := 480; V_FP : natural := 10; V_PULSE : natural := 2;  V_BP : natural := 33;
        V_POL    : std_logic := '0'
    );
    port (
        clk         : in  std_logic;
        rst         : in  std_logic;
        hcount      : out unsigned(9 downto 0);
        vcount      : out unsigned(9 downto 0);
        de          : out std_logic;   -- visible area
        hsync       : out std_logic;
        vsync       : out std_logic;
        frame_start : out std_logic    -- one pulse at the first blanking line after the visible area
    );
end entity;

architecture rtl of vga_timing is
    constant H_FRAME : natural := H_PIXELS + H_FP + H_PULSE + H_BP; -- 800
    constant V_FRAME : natural := V_PIXELS + V_FP + V_PULSE + V_BP; -- 525
    signal h, v : unsigned(9 downto 0) := (others => '0');
begin
    process (clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                h <= (others => '0');
                v <= (others => '0');
            elsif h = H_FRAME - 1 then
                h <= (others => '0');
                if v = V_FRAME - 1 then
                    v <= (others => '0');
                else
                    v <= v + 1;
                end if;
            else
                h <= h + 1;
            end if;
        end if;
    end process;

    hcount      <= h;
    vcount      <= v;
    de          <= '1' when h < H_PIXELS and v < V_PIXELS else '0';
    hsync       <= H_POL when h >= H_PIXELS + H_FP and h < H_PIXELS + H_FP + H_PULSE else not H_POL;
    vsync       <= V_POL when v >= V_PIXELS + V_FP and v < V_PIXELS + V_FP + V_PULSE else not V_POL;
    frame_start <= '1' when h = 0 and v = V_PIXELS else '0';
end architecture;
