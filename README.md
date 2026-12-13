# ice40-oscilloscope

A VGA oscilloscope for the **Olimex iCE40HX8K-EVB** (iCE40HX8K-CT256) with the
**iCE40-IO** add-on board providing the VGA connector and the **iCE40-ADC**
module (TI ADC08100, 8 bit, 100 MS/s) as the input. The internal test waveform
(a sine sweeping 200 kHz .. 3.2 MHz and back, see below) is also sent to an **iCE40-DAC** module (TI THS5641A) on the same bus. Output is 640x480 @ 60 Hz,
3 bits per colour.

## ADC08100 wiring

| Signal | EVB bus pin | FPGA pin | Ball |
|--------|-------------|----------|------|
| D0..D7 | 5, 7 ... 19 | PIO3_00..PIO3_07 | E4 B2 F5 B1 C1 C2 F4 D2 |
| ADC_CLK | 21 | PIO3_08 | G5 |
| buffer OE (SEL1 jumper, active low) | 23 | PIO3_09 | D1 |

The ADC is clocked at 100 MHz, forwarded from the FPGA through a DDR output
cell. D0..D7 are registered DDR inputs (`SB_IO` `PIN_TYPE "110100"`): every
pin is captured on both edges of the 100 MHz clock, and both captures reach
the fabric. The ADC08100 gives one sample per clock (100 MS/s is its
maximum), so the two captures hold the same sample, 5 ns apart. The
falling-edge capture is used by default, since that is where the ADC08100's
output (tOD 8.5 ns max + buffer) is stable. If the trace shows sparkle or
wrong bits on hardware, try the rising edge with `make ADC_RISE=1`.

## iCE40-DAC (THS5641A)

The DAC shares D0..D7 with the ADC (bus pins 5..19). Its clock is bus pin 31
(PIO3_13, ball E2) with the default CLK_E1 jumper. Every 25 MHz pixel period
is split into four 100 MHz cycles: the ADC buffer is switched to High-Z, the
FPGA drives a test-waveform sample, `dac_clk` rises in the middle of the
driven window, and the bus goes back to the ADC. The ADC is therefore read at
25 MS/s while the DAC is on (each sample is held for 4 clocks). The timing
diagram is in `rtl/adc_dac_bus.vhd`. `make USE_DAC=0` leaves the DAC idle
and reads the ADC at 100 MS/s. Cabling the DAC output to the ADC input shows
the test waveform through both converters.

## FM receiver (10 m FM)

By default (`USE_DEMOD=1`) the trace shows the output of a 1-bit narrowband
FM receiver for the 10 m FM segment (`rtl/fm_demod.vhd`). It is built the way
[How much radio do you actually need?](https://greenforest.io/how-much-radio-do-you-actually-need.html)
describes:

1. **1 bit.** The sample's MSB: 1 at or above mid-scale, 0 below.
2. **Mix.** A 32-bit DDS at 100 MHz (23 mHz steps) gives a square-wave LO in
   quadrature (the signs of cos and sin). Each term of `x * (cos - j sin)` is
   an XOR of sign bits, so I and Q just count up or down.
3. **Integrate and dump.** I and Q are summed over 5000 clocks, giving
   20 kS/s, -3 dB at about +-8.9 kHz and nulls every 20 kHz. The article uses
   about 259 kS/s for broadcast FM; 10 m FM is narrowband (+-2.5 to 5 kHz
   deviation, 10 kHz channels), so the window is about 12 times longer.
4. **FM.** `X = I(n-1)*Q(n) - Q(n-1)*I(n)`, which is `|z|^2 sin(dphi)` with
   `dphi = 2 pi df / 20 kHz`. It is zero on the channel and positive above it.
   There is no atan2 or division. The two products are computed one bit per
   clock, so no wide multiplier is needed.
5. **Display.** `128 + X/2^17`, clipped to 0..255. Mid-screen is the channel
   frequency, and higher frequencies go up the screen. In simulation, +1 kHz
   reads about +37, +2.5 kHz about +83, and the peak is +99 at +5 kHz. A
   neighbouring channel 10 kHz away gives 0, because the phase step there is
   exactly 180 degrees. So +-2.5 kHz deviation fills most of the screen and
   +-5 kHz reaches the top of the discriminator curve.

The article captures a comparator with a DDR input at 336 Mdecisions/s and
handles 16 lanes per clock, which is why it needs four products and a
Weaver-style sum and difference. Here there is one ADC sample per clock, so a
single complex mix already keeps the two sides of the LO apart. As in the
article, there is no amplitude normalisation and no de-emphasis.

**Tuning.** The receiver starts on 29.600 MHz. A long press on BUT1 (about
0.7 s) moves up one 10 kHz channel, then one more every 0.34 s while the
button stays down. It covers 29.510 to 29.700 MHz (the IARU Region 1 FM
segment) and wraps back to 29.510. A bar at the top left shows the channel:
1 block is 29.510, 10 is 29.600, and 20 is 29.700. The constants are
`CH_FIRST_KHZ`, `CH_STEP_KHZ`, `N_CH` and `CH_START` in `rtl/top.vhd`.
29.6 MHz is below the 50 MHz Nyquist limit at 100 MS/s, so it is tuned
directly.

**Build it with `USE_DAC=0` for the radio.** With the DAC on, the ADC is read
at 25 MS/s, and the band aliases to 4.5 to 4.7 MHz with a weaker image.

**Front end.** A 1-bit receiver only works when the wanted signal dominates
everything else in the ADC's bandwidth. An antenna needs a 10 m band-pass
filter and gain in front of the iCE40-ADC.

The timebase divides the receiver's 20 kS/s. One screen (640 samples) is
32 ms at the fastest setting. `make USE_DEMOD=0` gives the plain oscilloscope
at 100 MS/s.

## Test waveform

`rtl/test_signal.vhd` makes a pure sine (128 +- 100 on the 8-bit scale) from a
24-bit phase accumulator and a 1024-entry sine table in block RAM, at one
sample per 100 MHz clock. Its frequency sweeps exponentially from 200 kHz up
to 3.2 MHz and back down (about 1.9 s each way, 3.7 s per cycle): at the
fastest timebase the screen shows from 1.3 to 20 periods. It is shown
directly with `make USE_ADC=0` and sent to the DAC with `USE_DAC=1`. The
sweep speed is the `SWEEP_BITS` generic of `top` (one step every
2^SWEEP_BITS clocks, each step changes the frequency by 1/4096).

## References

- [OLIMEX/iCE40HX8K-EVB](https://github.com/OLIMEX/iCE40HX8K-EVB): board pinout,
  100 MHz clock divided to 25 MHz, build flow and programming
  (`demo/ice40hx8k-evb` for buttons/LEDs, `demo/ice40-io-video` for VGA).
- [ricsrdocasro/FPGA-Oscilloscope](https://github.com/ricsrdocasro/FPGA-Oscilloscope):
  screen layout (64x48 px graticule, green trace on black, dim grid). That design
  targets a DE10-Lite in VHDL and uses the MAX10 internal ADC, so only the display
  ideas carry over.

## Layout

```
board/ice40hx8k-evb.pcf   pins (EVB + iCE40-IO VGA) and clock constraints
rtl/top.vhd               clocking, controls, rendering
rtl/vga_timing.vhd        640x480@60 sync generator
rtl/scope_capture.vhd     triggered capture into a ping-pong BRAM buffer
rtl/adc_dac_bus.vhd       shared ADC08100 / THS5641A bus: clocks, turnaround, capture
rtl/fm_demod.vhd          1-bit NBFM receiver: DDS I/Q mix, integrate-and-dump, cross product
rtl/ice40_pkg.vhd         SB_IO component declaration
rtl/test_signal.vhd       internal test waveform (`make USE_ADC=0`)
rtl/button.vhd            button sync/debounce
sim/tb_top.vhd            self-checking testbench
sim/sb_io.vhd             SB_IO simulation model
sim/waves.opt             signals written to the waveform file
sim/vga_view.py           live VGA screen for the simulation (GTK 3)
```

## Controls

| Control | Function |
|---------|----------|
| BUT1 | next timebase, on release: sample rate (20 kS/s receiver output, or 100 MS/s with `USE_DEMOD=0`) divided by 1, 2, 4 ... 32768, then wraps |
| BUT1 held ~0.7 s | next 10 kHz channel, 29.510 .. 29.700 MHz (repeats every 0.34 s while held; bar at the top left) |
| BUT2 | run / hold (trace turns yellow while held) |
| LED1 | on when locked to a real trigger, off when auto-triggering |
| LED2 | on while running |

Trigger is rising edge at mid-scale (128); with no trigger for ~335 ms it auto-triggers.

## Build

The design is written in VHDL-2008. Synthesis uses GHDL through the
[ghdl-yosys-plugin](https://github.com/ghdl/ghdl-yosys-plugin), then the same
flow as the Olimex demo: yosys, nextpnr-ice40, icepack.

```sh
make            # build/scope.bin
make USE_ADC=0  # internal test waveform instead of the ADC (run `make clean` first)
make USE_DEMOD=0  # plain oscilloscope instead of the FM receiver (`make clean` first)
make ADC_RISE=1   # use the ADC data's rising-edge capture (`make clean` first)
make rpt        # optional icetime report
make prog       # program with iceprogduino (OLIMEXINO-32U4 as programmer)
```

Toolchain options:

- [OSS CAD Suite](https://github.com/YosysHQ/oss-cad-suite-build): yosys there
  has GHDL built in, so use `make GHDL_MODULE=`.
- Debian/Ubuntu packages:
  `sudo apt install ghdl yosys yosys-plugin-ghdl nextpnr-ice40 fpga-icestorm`.
  On Ubuntu 24.04 the plugin looks for the GHDL libraries in the wrong place;
  build with `GHDL_PREFIX=/usr/lib/ghdl/mcode/vhdl make`.

The YoWASP packages used for the Verilog version do not include GHDL.

## Simulation

```sh
make sim                  # testbench, waveform in waves/tb_top.ghw
make sim STOP_TIME=5ms    # short run
make sim WAVE=vcd         # waves/tb_top.vcd instead
gtkwave waves/tb_top.ghw
make view                 # live VGA window while the testbench runs
```

`sim/tb_top.vhd` drives every input of the design: the 100 MHz clock, bouncy
presses on BUT1 and BUT2, and the shared ADC/DAC bus through models of the
ADC08100 + 74ALVC244 and the 74ACT244 + THS5641A. The DAC output is looped
back to the ADC input. It checks the VGA sync timing, that a trace is drawn,
LED1/LED2, run/hold colours, auto-trigger, bus turnaround (no contention),
DAC setup/hold and the values sent to the DAC (a sine that must sweep its
whole 200 kHz .. 3.2 MHz range), and ends with PASS or FAIL.
The full run is about 67 ms of simulated time (four VGA frames) and takes
2 to 5 minutes; the button debounce and auto-trigger timeouts are shortened
through generics, and the test sine sweeps 64 times faster (up and down in
58 ms), so `make view` shows a different frequency in every frame. The testbench only looks at the FPGA pins (no VHDL-2008
external names, which crash GHDL's LLVM backend), so the timebase steps are
not self-checked: look at `dut/timebase` and the ADC clock in the waveform.

The waveform holds the signals listed in `sim/waves.opt` (the 100 MHz clocks
are left out), about 280 MB for the full run; `make sim WAVE_OPT=` writes
every signal, about 50 MB per simulated millisecond.

### GHDL

Any GHDL 4.x or newer with VHDL-2008 works, with the mcode or the LLVM/GCC
backend. GHDL runs inside `build/sim`; with LLVM/GCC the testbench
executable and object files are left there and run directly.

- Debian/Ubuntu: `sudo apt install ghdl` (mcode) or `ghdl-llvm`.
- macOS: the Homebrew cask is disabled; use the
  macOS build from the [GHDL releases](https://github.com/ghdl/ghdl/releases)
  (LLVM backend) or
  [OSS CAD Suite](https://github.com/YosysHQ/oss-cad-suite-build), then
  `make sim GHDL=/path/to/bin/ghdl` if it is not on the PATH.
- Tested with GHDL 4.1 (mcode and LLVM) and GHDL 6.0.0 (LLVM).

### Live VGA window

`make view` streams the picture through a named pipe to `sim/vga_view.py`,
which needs PyGObject with GTK 3 or GTK 4. The window updates line by line,
so a frame takes about as long as 17 ms of simulation (roughly 30 s to a
minute). Closing the window stops the simulation.

`make view` first looks for a Python that can open the window: `PYTHON`
(default `python3`), then Homebrew's `python3`, the other `python3*` on the
PATH, and those in `/opt/homebrew/bin`, `/usr/local/bin` and `/usr/bin`. If none can, it stops
with the install steps. `python3 sim/vga_view.py --check` tells you whether a
given Python is ready.

Install for your system:

- macOS (Homebrew):

  ```sh
  brew install pygobject3 gtk+3          # or gtk4
  make view PYTHON=$(brew --prefix)/bin/python3
  ```

  `pygobject3` installs the `gi` module for Homebrew's Python (not Apple's
  `/usr/bin/python3`) and pulls in `gobject-introspection`, which holds the
  GLib and cairo typelibs. `Typelib file for namespace 'cairo'` means it is
  missing: `brew install gobject-introspection`.
- macOS with pip (a venv or a python.org Python):

  ```sh
  brew install gtk+3 gobject-introspection cairo pkgconf
  pip install PyGObject
  ```

  If the typelibs are not found, set
  `GI_TYPELIB_PATH=$(brew --prefix)/lib/girepository-1.0`.
- Debian/Ubuntu: `sudo apt install python3-gi gir1.2-gtk-3.0 gir1.2-freedesktop`
  (or `gir1.2-gtk-4.0`). `gir1.2-freedesktop` holds the cairo typelib.
- Fedora: `sudo dnf install python3-gobject gtk3`
- Arch: `sudo pacman -S python-gobject gtk3`

`VGA_VIEW_GTK=4 make view` prefers GTK 4 when both are installed.

## Next steps

- Trigger level / slope controls (e.g. via the PS/2 port on iCE40-IO).
