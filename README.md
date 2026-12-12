# ice40-oscilloscope

A VGA oscilloscope for the **Olimex iCE40HX8K-EVB** (iCE40HX8K-CT256) with the
**iCE40-IO** add-on board providing the VGA connector and the **iCE40-ADC**
module (TI ADC08100, 8 bit, 100 MS/s) as the input. Output is 640x480 @ 60 Hz,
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
`rtl/adc08100.vhd`.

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
rtl/adc08100.vhd          ADC08100 clock forwarding and data capture
rtl/test_signal.vhd       internal test waveform (`make USE_ADC=0`)
rtl/button.vhd            button sync/debounce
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

## Next steps

- Trigger level / slope controls (e.g. via the PS/2 port on iCE40-IO).
