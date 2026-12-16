-- 8-bit FM receiver: the ADC sample is mixed down with a sine/cosine NCO,
-- integrated and dumped, and demodulated as the phase step between dumps.
--
--   x        the 8-bit ADC sample as a signed value (offset binary: MSB
--            flipped, so mid-scale 128 is 0).
--   NCO      32-bit phase accumulator, f_LO = inc * 100 MHz / 2^32. Its top
--            8 bits address a 256-entry table (one block RAM, 256 x 16) that
--            holds cos and -sin, each 8-bit signed, amplitude 127.
--   mix      z = x * (cos - j sin): I = x * cos, Q = x * (-sin). The two
--            8 x 8 products use pipelined shift-and-add multipliers (mul8s),
--            since the iCE40HX has no DSP blocks.
--   I&D      I and Q are summed over N_DUMP clocks (rectangular window), then
--            dumped. N_DUMP = 5000: 100 MHz / 5000 = 20 kS/s, -3 dB at
--            ~+-8.9 kHz, nulls every 20 kHz. A tone at f_LO + df turns z at +df.
--   phase    the angle of each dumped z is found with a CORDIC in vectoring
--            mode (one shift per clock, ~150 clocks per dump, so no barrel
--            shifter), as a 16-bit fraction of a full turn.
--   FM       dphi = angle(n) - angle(n-1), wrapping at +-180 degrees:
--            df = dphi / 2^16 * 20 kHz. 0 at f_LO, positive above it, linear
--            and unambiguous within +-10 kHz, and independent of the signal
--            level (the old 1-bit cross product read |z|^2 sin(dphi)).
--   output   128 + dphi / 2^SHIFT, clipped to 0..255, one value per dump.
--            SHIFT = 7: +-5 kHz deviation is +-128 (full screen), 1 kHz = 25.6.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

-- Signed 8 x 8 multiplier, p = a * b, latency 4 clocks. Partial products of
-- a by each bit of b (the top bit of b has negative weight) are added in a
-- registered tree, so each stage is one 16-bit carry chain.
entity mul8s is
    port (
        clk : in  std_logic;
        a   : in  signed(7 downto 0);
        b   : in  signed(7 downto 0);
        p   : out signed(15 downto 0)
    );
end entity;

architecture rtl of mul8s is
    signal a_r, b_r : signed(7 downto 0) := (others => '0');
    signal s0, s1, s2, s3 : signed(15 downto 0) := (others => '0');
    signal t0, t1, p_r : signed(15 downto 0) := (others => '0');
begin
    process (clk)
        type pp_t is array (0 to 7) of signed(15 downto 0);
        variable pp : pp_t;
    begin
        if rising_edge(clk) then
            a_r <= a;
            b_r <= b;
            for k in 0 to 7 loop
                if b_r(k) = '1' then
                    pp(k) := shift_left(resize(a_r, 16), k);
                else
                    pp(k) := (others => '0');
                end if;
            end loop;
            s0 <= pp(0) + pp(1);
            s1 <= pp(2) + pp(3);
            s2 <= pp(4) + pp(5);
            s3 <= pp(6) - pp(7);
            t0 <= s0 + s1;
            t1 <= s2 + s3;
            p_r <= t0 + t1;
        end if;
    end process;
    p <= p_r;
end architecture;

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

entity fm_demod is
    generic (
        N_DUMP : positive := 5000;         -- integrate-and-dump length (> 200, < 131000)
        SHIFT  : natural  := 7             -- output scale: dphi / 2^SHIFT (1 .. 15)
    );
    port (
        clk     : in  std_logic;           -- 100 MHz
        inc     : in  unsigned(31 downto 0);  -- LO tuning word
        x_in    : in  unsigned(7 downto 0);   -- ADC sample, offset binary
        demod   : out unsigned(7 downto 0);   -- demodulated output, 128 = f_LO
        demod_en: out std_logic            -- one clock per new output value
    );
end entity;

architecture rtl of fm_demod is
    -- smallest signed width that holds +-n
    function width(n : positive) return positive is
        variable w : positive := 2;
    begin
        while 2**(w - 1) - 1 < n loop
            w := w + 1;
        end loop;
        return w;
    end function;
    -- I/Q accumulator width: |x * c| <= 128 * 127 < 2^14 per clock
    constant W  : positive := width(N_DUMP * 16384);
    -- The CORDIC works on the top CI bits of I and Q, plus 2 guard bits for
    -- its gain (1.65) and the sqrt(2) of a diagonal vector.
    constant CI : positive := 22;
    constant TR : natural := W - CI;       -- low bits dropped (W > CI for N_DUMP > 128)
    constant CW : positive := CI + 2;

    -- NCO table: cos and -sin, 8-bit signed each
    type rom_t is array (0 to 255) of std_logic_vector(15 downto 0);
    function lo_table return rom_t is
        variable t : rom_t;
        variable c, s : integer;
    begin
        for i in t'range loop
            c := integer(round(127.0 * cos(MATH_2_PI * real(i) / 256.0)));
            s := integer(round(127.0 * sin(MATH_2_PI * real(i) / 256.0)));
            t(i) := std_logic_vector(to_signed(c, 8)) & std_logic_vector(to_signed(-s, 8));
        end loop;
        return t;
    end function;
    constant LO_ROM : rom_t := lo_table;

    -- CORDIC angles atan(2^-k) in 1/65536 of a turn
    constant NIT : positive := 15;
    type atan_t is array (0 to NIT - 1) of integer;
    constant ATAN : atan_t := (8192, 4836, 2555, 1297, 651, 326, 163, 81,
                               41, 20, 10, 5, 3, 1, 1);

    signal phase   : unsigned(31 downto 0) := (others => '0');
    signal x0, x1, x2 : signed(7 downto 0) := (others => '0');
    signal lo      : std_logic_vector(15 downto 0) := (others => '0');
    signal p_i, p_q : signed(15 downto 0);

    signal acc_i, acc_q : signed(W - 1 downto 0) := (others => '0');
    signal i_new, q_new : signed(W - 1 downto 0) := (others => '0');
    signal cnt     : natural range 0 to N_DUMP - 1 := 0;
    signal dump    : std_logic := '0';

    -- CORDIC, one step per state
    type state_t is (IDLE, FOLD, LOAD, SHIFTING, ROTATE, DIFF, SCALE, CLIP);
    signal state   : state_t := IDLE;
    signal vi, vq, si, sq : signed(CW - 1 downto 0) := (others => '0');
    signal ang, ang_old : unsigned(15 downto 0) := (others => '0');
    signal k, n    : natural range 0 to NIT - 1 := 0;
    signal at_r    : unsigned(15 downto 0) := (others => '0');   -- ATAN(k)
    signal d_r     : signed(15 downto 0) := (others => '0');
    signal y_r     : signed(17 downto 0) := (others => '0');
    signal out_r   : unsigned(7 downto 0) := to_unsigned(128, 8);
    signal en_r    : std_logic := '0';
begin
    -- ---- NCO and mixer ----
    process (clk)
    begin
        if rising_edge(clk) then
            phase <= phase + inc;
            lo    <= LO_ROM(to_integer(phase(31 downto 24)));   -- block RAM read
            x0    <= signed(x_in xor x"80");
            x1    <= x0;
            x2    <= x1;                -- an offset to lo only shifts the LO phase
        end if;
    end process;

    u_mi : entity work.mul8s
        port map (clk => clk, a => x2, b => signed(lo(15 downto 8)), p => p_i);
    u_mq : entity work.mul8s
        port map (clk => clk, a => x2, b => signed(lo(7 downto 0)), p => p_q);

    process (clk)
    begin
        if rising_edge(clk) then
            -- ---- integrate and dump ----
            dump <= '0';
            if cnt = N_DUMP - 1 then
                cnt   <= 0;
                dump  <= '1';
                i_new <= acc_i + p_i;
                q_new <= acc_q + p_q;
                acc_i <= (others => '0');
                acc_q <= (others => '0');
            else
                cnt   <= cnt + 1;
                acc_i <= acc_i + p_i;
                acc_q <= acc_q + p_q;
            end if;

            -- ---- CORDIC vectoring: angle of (i_new, q_new) ----
            -- First fold z into the right half plane (I >= 0) by a 180 degree
            -- turn, then rotate it onto the I axis by +-atan(2^-k), k = 0 ..
            -- NIT-1, summing the angles. The shift by k is done one bit per
            -- clock (SHIFTING) on copies of I and Q.
            en_r <= '0';
            case state is
                when IDLE =>
                    if dump = '1' then
                        vi    <= resize(shift_right(i_new, TR), CW);
                        vq    <= resize(shift_right(q_new, TR), CW);
                        k     <= 0;
                        state <= FOLD;
                    end if;
                when FOLD =>
                    if vi(CW - 1) = '1' then
                        vi  <= -vi;
                        vq  <= -vq;
                        ang <= x"8000";
                    else
                        ang <= x"0000";
                    end if;
                    state <= LOAD;
                when LOAD =>
                    si    <= vi;
                    sq    <= vq;
                    n     <= k;
                    at_r  <= to_unsigned(ATAN(k), 16);
                    state <= SHIFTING;
                when SHIFTING =>
                    if n = 0 then
                        state <= ROTATE;
                    else
                        si <= shift_right(si, 1);
                        sq <= shift_right(sq, 1);
                        n  <= n - 1;
                    end if;
                when ROTATE =>
                    if vq(CW - 1) = '0' then       -- Q >= 0: turn clockwise
                        vi  <= vi + sq;
                        vq  <= vq - si;
                        ang <= ang + at_r;
                    else
                        vi  <= vi - sq;
                        vq  <= vq + si;
                        ang <= ang - at_r;
                    end if;
                    if k = NIT - 1 then
                        state <= DIFF;
                    else
                        k     <= k + 1;
                        state <= LOAD;
                    end if;
                when DIFF =>
                    -- phase step, wrapping at +-180 degrees, rounded and scaled
                    d_r     <= signed(ang - ang_old);
                    ang_old <= ang;
                    state   <= SCALE;
                when SCALE =>
                    y_r     <= shift_right(resize(d_r, 18) + 2**(SHIFT - 1), SHIFT) + 128;
                    state   <= CLIP;
                when CLIP =>
                    if y_r < 0 then
                        out_r <= (others => '0');
                    elsif y_r > 255 then
                        out_r <= (others => '1');
                    else
                        out_r <= unsigned(y_r(7 downto 0));
                    end if;
                    en_r  <= '1';
                    state <= IDLE;
            end case;
        end if;
    end process;
    demod    <= out_r;
    demod_en <= en_r;
end architecture;
