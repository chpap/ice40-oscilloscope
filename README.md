# ice40-oscilloscope

A VGA oscilloscope for the **Olimex iCE40HX8K-EVB** (iCE40HX8K-CT256) with the
**iCE40-IO** add-on board providing the VGA connector and the **iCE40-ADC**
module (TI ADC08100, 8 bit, 100 MS/s) as the input. The internal test waveform
An **iCE40-DAC** module (TI THS5641A) on the same bus outputs the FM receiver's demodulated signal (or, with `USE_DEMOD=0`, the internal test waveform, a 29.6 MHz FM signal, see below). Output is 640x480 @ 60 Hz,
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
(PIO3_13, ball E2) with the default CLK_E1 jumper. A DAC write takes one
25 MHz pixel period, split into four 100 MHz cycles: the ADC buffer is
switched to High-Z, the FPGA drives the value, `dac_clk` rises in the middle
of the driven window, and the bus goes back to the ADC. The ADC sample is
held for the other 3 cycles of that period. The timing diagram is in
`rtl/adc_dac_bus.vhd`.

What the DAC gets:

- **FM receiver (`USE_DEMOD=1`, default):** the demodulated signal, the same
  8-bit value as the trace (128 = on the channel, +-5 kHz deviation = full
  scale), one write per new value at 20 kS/s. Only 3 ADC samples in 5000
  are held, so the receiver still sees 100 MS/s. The output is a 20 kS/s
  staircase: put a low-pass filter (about 5 kHz) and an amplifier after it
  to listen.
- **Plain scope (`USE_DEMOD=0`):** the internal test waveform, written every
  period, so the ADC is read at 25 MS/s. Cabling the DAC output to the ADC
  input shows the test waveform through both converters.

`make USE_DAC=0` leaves the DAC idle and reads the ADC at 100 MS/s.

## FM receiver (10 m FM)

By default (`USE_DEMOD=1`) the trace shows the output of an 8-bit
narrowband FM receiver for the 10 m FM segment (`rtl/fm_demod.vhd`):

1. **8 bits.** The full ADC sample, as a signed value (offset binary with the
   MSB flipped, so mid-scale is 0).
2. **Mix.** A 32-bit NCO at 100 MHz (23 mHz steps). The top 8 bits of its
   phase address a 256-entry table in one block RAM holding cos and -sin
   (8-bit signed, amplitude 127). `I = x * cos` and `Q = x * (-sin)` come
   from two pipelined 8 x 8 shift-and-add multipliers, since the iCE40HX
   has no DSP blocks.
3. **Integrate and dump.** I and Q are summed over 5000 clocks, giving
   20 kS/s, -3 dB at about +-8.9 kHz and nulls every 20 kHz.
4. **Phase.** A CORDIC in vectoring mode finds the angle of each dumped
   `I + jQ` as a 16-bit fraction of a turn. It shifts one bit per clock, so
   there is no barrel shifter, and takes about 150 of the 5000 clocks.
5. **FM.** `dphi = angle(n) - angle(n-1)`, wrapping at +-180 degrees, so
   `df = dphi / 2^16 * 20 kHz`. It is zero on the channel, positive above
   it, linear within +-10 kHz and does not depend on the signal level.
6. **Display.** `128 + dphi/2^7`, clipped to 0..255. Mid-screen is the
   channel frequency and higher frequencies go up the screen: 1 kHz is
   about 26 steps, and +-5 kHz deviation fills the screen. The scale is the
   `SHIFT` generic of `fm_demod`.

There is no de-emphasis and no squelch: with no signal the phase is random
and the trace shows noise.

**Tuning.** The receiver starts on 29.600 MHz. A long press on BUT1 (about
0.7 s) moves up one 10 kHz channel, then one more every 0.34 s while the
button stays down. It covers 29.510 to 29.700 MHz (the IARU Region 1 FM
segment) and wraps back to 29.510. A bar at the top left shows the channel:
1 block is 29.510, 10 is 29.600, and 20 is 29.700. The constants are
`CH_FIRST_KHZ`, `CH_STEP_KHZ`, `N_CH` and `CH_START` in `rtl/top.vhd`.
29.6 MHz is below the 50 MHz Nyquist limit at 100 MS/s, so it is tuned
directly.

**Audio out.** With `USE_DAC=1` (the default) the demodulated signal also
goes to the iCE40-DAC (see above). This costs the receiver only 3 held ADC
samples per 5000.

**Front end.** An antenna needs a 10 m band-pass filter and gain in front
of the iCE40-ADC; strong signals elsewhere in the 50 MHz bandwidth still
use up the 8-bit range.

The timebase divides the receiver's 20 kS/s. One screen (640 samples) is
32 ms at the fastest setting. `make USE_DEMOD=0` gives the plain oscilloscope
at 100 MS/s.

## Test waveform

`rtl/test_signal.vhd` makes an FM signal for the receiver: a 29.6 MHz sine
carrier (128 +- 100 on the 8-bit scale), frequency modulated by a 1 kHz tone
with +-2.5 kHz peak deviation, at one sample per 100 MHz clock. The carrier
comes from a 32-bit phase accumulator and a 1024-entry sine table in block
RAM. The tone has its own phase accumulator and a 256-entry table that holds
the deviation directly as a tuning-word offset, so no multiplier is needed.
The generics `F_CARRIER_HZ`, `F_TONE_HZ` and `DEV_HZ` set the three values.

`make USE_ADC=0` feeds it to the receiver, which starts on the same
29.600 MHz channel, so the trace shows the 1 kHz tone at about +-64 steps. With `USE_DEMOD=0`
the scope shows the carrier itself (about 3.4 samples per period). With
`USE_DEMOD=0 USE_DAC=1` it is also sent to the DAC, which is then updated at
25 MS/s, so the DAC output is the carrier aliased to 4.6 MHz.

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
rtl/fm_demod.vhd          8-bit NBFM receiver: sin/cos NCO mix, integrate-and-dump, CORDIC phase difference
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
DAC setup/hold and the values sent to the DAC, and ends with PASS or FAIL.
(The DAC value check was written for the old 200 kHz .. 3.2 MHz sine sweep
and has not been updated for the 29.6 MHz FM test signal.)
The full run is about 67 ms of simulated time (four VGA frames) and takes
2 to 5 minutes; the button debounce and auto-trigger timeouts are shortened
through generics. The testbench only looks at the FPGA pins (no VHDL-2008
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
