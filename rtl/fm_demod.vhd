-- 1-bit FM receiver, after "How much radio do you actually need?"
-- (greenforest.io): the input is cut to one bit at mid-scale, mixed down with
-- a square-wave quadrature LO by XOR, integrated and dumped, and demodulated
-- with the cross product of successive I/Q vectors (no atan2).
--
--   bit_in   '1' when the sample is at or above mid-scale (sample MSB).
--   LO       32-bit phase accumulator, f_LO = inc * 100 MHz / 2^32. Its top
--            two bits give the signs of cos and sin (square waves 90 deg apart).
--   mix      z = x * (cos - j sin), with x, cos, sin all +-1: each term is an
--            XOR of sign bits, so I and Q just count up or down by one.
--   I&D      I and Q are summed over N_DUMP clocks (rectangular window), then
--            dumped. The article uses ~259 kS/s for broadcast FM; for
--            narrowband FM (10 m, +-2.5..5 kHz deviation, 10 kHz channels)
--            the default is N_DUMP = 5000: 100 MHz / 5000 = 20 kS/s, -3 dB at
--            ~+-8.9 kHz, nulls every 20 kHz. A tone at f_LO + df turns z at +df.
--   FM       X = I(n-1) * Q(n) - Q(n-1) * I(n) = |z(n-1)| |z(n)| sin(dphi):
--            0 at f_LO, positive above it. dphi = 2 pi df / 20 kHz, so the
--            output peaks at +-5 kHz and is unambiguous within +-10 kHz.
--   output   128 + X / 2^SHIFT, clipped to 0..255, one value per dump.
--
-- The article's receiver captures a comparator with a DDR input at 336
-- Mdecisions/s and builds 16 lanes per clock, which is why it needs four
-- products and a sum/difference (Weaver) step. Here there is one sample per
-- clock, so a single complex mix z = x * conj(LO) already keeps the upper and
-- lower side of f_LO apart (they turn z in opposite directions).
--
-- As in the article there is no amplitude normalisation: the 1-bit input has
-- a fixed level, but |z| still varies by up to 2:1 with the phase between the
-- input and the square-wave LO, which shows up as ripple on the output.
--
-- The two products are computed one bit per clock (2 * W + 1 clocks), so no
-- wide multiplier is needed at 100 MHz.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity fm_demod is
    generic (
        N_DUMP : positive := 5000;         -- integrate-and-dump length (> 2 * W + 2)
        SHIFT  : natural  := 17            -- output scale: X / 2^SHIFT
    );
    port (
        clk     : in  std_logic;           -- 100 MHz
        inc     : in  unsigned(31 downto 0);  -- LO tuning word
        bit_in  : in  std_logic;           -- 1-bit input, '1' = above mid-scale
        demod   : out unsigned(7 downto 0);   -- demodulated output, 128 = f_LO
        demod_en: out std_logic            -- one clock per new output value
    );
end entity;

architecture rtl of fm_demod is
    -- I/Q width: smallest signed width that holds +-N_DUMP
    function width(n : positive) return positive is
        variable w : positive := 2;
    begin
        while 2**(w - 1) - 1 < n loop
            w := w + 1;
        end loop;
        return w;
    end function;
    constant W  : positive := width(N_DUMP);
    constant PW : natural := 2 * W + 1;    -- product sum width
    -- The partial products' lowest TR bits are dropped before adding, which
    -- keeps the adder short. The error is below 2 * W * 2^TR, under 0.1 of
    -- an output step for TR <= SHIFT - 4.
    constant TR : natural := 8;

    signal phase   : unsigned(31 downto 0) := (others => '0');
    signal neg_i, neg_q : std_logic := '0';   -- sign of this clock's I and Q term
    signal acc_i, acc_q : signed(W - 1 downto 0) := (others => '0');
    signal cnt     : natural range 0 to N_DUMP - 1 := 0;
    signal dump    : std_logic := '0';

    -- I/Q of the last two dumps
    signal i_new, q_new, i_old : signed(W - 1 downto 0) := (others => '0');
    signal nq_old  : signed(2 * W downto 0) := (others => '0');   -- -Q(n-1), widened

    -- serial multiplier: X = i_old * q_new + nq_old * i_new
    signal step    : natural range 0 to 2 * W := 0;
    signal busy, top_bit, last : std_logic := '0';
    signal m       : signed(PW - 1 downto 0) := (others => '0');   -- multiplicand << k
    signal mult    : signed(W - 1 downto 0) := (others => '0');    -- multiplier >> k
    signal x       : signed(PW - TR - 1 downto 0) := (others => '0');   -- X / 2^TR
    signal out_r   : unsigned(7 downto 0) := to_unsigned(128, 8);
    signal fin, fin2 : std_logic := '0';
    signal y_r     : signed(2 * W - SHIFT + 1 downto 0) := (others => '0');
    signal en_r    : std_logic := '0';
begin
    process (clk)
        variable y  : signed(PW - SHIFT downto 0);
    begin
        if rising_edge(clk) then
            -- LO and mixer: x = +1 for bit_in = '1'. cos < 0 when the top two
            -- phase bits differ, sin < 0 when the top bit is set; the Q term
            -- is -x * sin.
            phase <= phase + inc;
            neg_i <= (not bit_in) xor (phase(31) xor phase(30));
            neg_q <= not ((not bit_in) xor phase(31));

            -- integrate and dump
            en_r <= '0';
            dump <= '0';
            if cnt = N_DUMP - 1 then
                cnt   <= 0;
                dump  <= '1';
                i_new <= acc_i + (1 - 2 * to_integer(unsigned'('0' & neg_i)));
                q_new <= acc_q + (1 - 2 * to_integer(unsigned'('0' & neg_q)));
                i_old <= i_new;
                nq_old <= -resize(q_new, PW);   -- registered here: keeps the negation off the multiplier path
                acc_i <= (others => '0');
                acc_q <= (others => '0');
            else
                cnt <= cnt + 1;
                if neg_i = '1' then acc_i <= acc_i - 1; else acc_i <= acc_i + 1; end if;
                if neg_q = '1' then acc_q <= acc_q - 1; else acc_q <= acc_q + 1; end if;
            end if;

            -- cross product, one multiplier bit per clock (two's complement:
            -- the top bit has negative weight). busy / top_bit / second /
            -- last are decoded from step a clock ahead, so the wide adder's
            -- enable comes straight from flip-flops.
            if dump = '1' then
                step    <= 0;
                busy    <= '1';
                top_bit <= '0';
                last    <= '0';
                x       <= to_signed(2**(SHIFT - TR - 1), x'length);   -- rounds X / 2^SHIFT
                m       <= resize(i_old, PW);
                mult    <= q_new;
            elsif busy = '1' then
                if mult(0) = '1' then
                    if top_bit = '1' then
                        x <= x - m(PW - 1 downto TR);
                    else
                        x <= x + m(PW - 1 downto TR);
                    end if;
                end if;
                if step = W - 1 then            -- second product
                    m    <= nq_old;
                    mult <= i_new;
                else
                    m    <= shift_left(m, 1);
                    mult <= shift_right(mult, 1);
                end if;
                step    <= step + 1;
                top_bit <= '1' when step + 1 = W - 1 or step + 1 = 2 * W - 1 else '0';
                last    <= '1' when step + 1 = 2 * W - 1 else '0';
                if last = '1' then
                    busy <= '0';
                end if;
            end if;

            -- output: scale and offset the clock after the last step, clip the
            -- clock after that
            fin  <= busy and last;
            fin2 <= fin;
            if fin = '1' then
                y_r <= resize(shift_right(x, SHIFT - TR), y_r'length) + 128;
            end if;
            if fin2 = '1' then
                y := y_r;
                if y < 0 then
                    out_r <= (others => '0');
                elsif y > 255 then
                    out_r <= (others => '1');
                else
                    out_r <= unsigned(y(7 downto 0));
                end if;
                en_r <= '1';
            end if;
        end if;
    end process;
    demod    <= out_r;
    demod_en <= en_r;
end architecture;
