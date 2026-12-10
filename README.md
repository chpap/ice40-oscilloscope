# ice40-oscilloscope

A VGA oscilloscope for the **Olimex iCE40HX8K-EVB** (iCE40HX8K-CT256) with the
**iCE40-IO** add-on board providing the VGA connector. Output is 640x480 @ 60 Hz,
3 bits per colour.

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
rtl/top.v                 clocking, controls, rendering
rtl/vga_timing.v          640x480@60 sync generator
rtl/scope_capture.v       triggered capture into a ping-pong BRAM buffer
rtl/test_signal.v         internal test waveform (stand-in for an ADC)
rtl/button.v              button sync/debounce
```

## Controls

| Control | Function |
|---------|----------|
| BUT1 | next timebase: one sample every 1, 2, 4 ... 128 pixel clocks (25 MHz down to ~195 kS/s) |
| BUT2 | run / hold (trace turns yellow while held) |
| LED1 | on when locked to a real trigger, off when auto-triggering |
| LED2 | on while running |

Trigger is rising edge at mid-scale (128); with no trigger for ~170 ms it auto-triggers.

## Build

Same flow as the Olimex demo: yosys, nextpnr-ice40, icepack.

```sh
make            # build/scope.bin
make rpt        # optional icetime report
make prog       # program with iceprogduino (OLIMEXINO-32U4 as programmer)
```

Without a native icestorm install you can use the YoWASP packages:

```sh
pip install yowasp-yosys yowasp-nextpnr-ice40
make YOSYS=yowasp-yosys NEXTPNR=yowasp-nextpnr-ice40 ICEPACK=yowasp-icepack
```

## Next steps

- Replace `rtl/test_signal.v` with an ADC interface on the EVB's 34-pin bus.
- Trigger level / slope controls (e.g. via the PS/2 port on iCE40-IO).
