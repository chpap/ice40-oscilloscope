# ice40-oscilloscope

A VGA oscilloscope for the **Olimex iCE40HX8K-EVB** (iCE40HX8K-CT256) with the
**iCE40-IO** add-on board providing the VGA connector and the **iCE40-ADC**
module (TI ADC08100, 8 bit, 100 MS/s) as the input. The internal test waveform
is also sent to an **iCE40-DAC** module (TI THS5641A) on the same bus. Output is 640x480 @ 60 Hz,
3 bits per colour.

## ADC08100 wiring

| Signal | EVB bus pin | FPGA pin | Ball |
|--------|-------------|----------|------|
| D0..D7 | 5, 7 ... 19 | PIO3_00..PIO3_07 | E4 B2 F5 B1 C1 C2 F4 D2 |
| ADC_CLK | 21 | PIO3_08 | G5 |
| buffer OE (SEL1 jumper, active low) | 23 | PIO3_09 | D1 |

The ADC is clocked at 100 MHz, forwarded from the FPGA through a DDR output
cell. Data is captured in the IO cells on the falling edge of the 100 MHz clock,
which is where the ADC08100's output (tOD 8.5 ns max + buffer) is stable. If
the trace shows sparkle or wrong bits on hardware, set `SAMPLE_NEGEDGE => false` in
`rtl/adc_dac_bus.vhd` (only possible with `USE_DAC=0`).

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
| BUT1 | next timebase: 100 MS/s divided by 1, 2, 4 ... 32768 (down to ~3 kS/s), then wraps |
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
LED1/LED2, run/hold colours, all 16 timebases and their sample rates,
auto-trigger, bus turnaround (no contention), DAC setup/hold and the values
sent to the DAC, and ends with PASS or FAIL. The full run is about 67 ms of
simulated time (four VGA frames) and takes a few minutes; the button
debounce and auto-trigger timeouts are shortened through generics.

The waveform holds the signals listed in `sim/waves.opt` (the 100 MHz clocks
are left out), about 280 MB for the full run; `make sim WAVE_OPT=` writes every signal, about 50 MB per
simulated millisecond.

`make view` streams the picture through a named pipe to `sim/vga_view.py`,
which needs PyGObject with GTK 3 (`sudo apt install python3-gi
gir1.2-gtk-3.0`). The window updates line by line, so a frame takes about
as long as 17 ms of simulation (roughly a minute). Closing the window stops
the simulation.

## Next steps

- Trigger level / slope controls (e.g. via the PS/2 port on iCE40-IO).
