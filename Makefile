# Build flow follows the Olimex iCE40HX8K-EVB demo, with VHDL sources:
#   GHDL (through the ghdl-yosys-plugin) + yosys -> nextpnr-ice40 -> icepack (+ icetime report),
#   program with iceprogduino.
# Tool names can be overridden, e.g. `make YOSYS=/opt/oss-cad-suite/bin/yosys`.
# If GHDL is built into yosys (as in OSS CAD Suite) use `make GHDL_MODULE=`.

PROJ    = scope
TOP     = top
PIN_DEF = board/ice40hx8k-evb.pcf
DEVICE  = hx8k
PACKAGE = ct256
# Analysis order matters for VHDL: entities before the units that instantiate them.
SRC     = rtl/ice40_pkg.vhd rtl/button.vhd rtl/vga_timing.vhd rtl/test_signal.vhd rtl/adc_dac_bus.vhd \
          rtl/fm_demod.vhd rtl/scope_capture.vhd rtl/top.vhd
GHDL_FLAGS = --std=08 -Wno-binding
BUILD   = build
# USE_ADC=0 builds with the internal test waveform instead of the iCE40-ADC module
# (run `make clean` when switching).
USE_ADC ?= 1
# USE_DAC=0 leaves the iCE40-DAC idle and samples the ADC on every 100 MHz clock.
USE_DAC ?= 1
# USE_DEMOD=0 shows the input itself instead of the FM receiver's output.
USE_DEMOD ?= 1
# ADC_RISE=1 uses the rising-edge capture of the ADC data (DDR input) instead
# of the falling-edge one.
ADC_RISE ?= 0
VARIANT = -gUSE_ADC=$(USE_ADC) -gUSE_DAC=$(USE_DAC) -gUSE_DEMOD=$(USE_DEMOD) -gADC_RISE=$(ADC_RISE)

YOSYS   ?= yosys
GHDL_MODULE ?= -m ghdl
NEXTPNR ?= nextpnr-ice40
ICEPACK ?= icepack
ICETIME ?= icetime
PROG    ?= iceprogduino
GHDL    ?= ghdl
PYTHON  ?= python3

all: $(BUILD)/$(PROJ).bin

$(BUILD)/$(PROJ).json: $(SRC)
	@mkdir -p $(BUILD)
	$(YOSYS) $(GHDL_MODULE) -q -l $(BUILD)/yosys.log \
	  -p 'ghdl $(GHDL_FLAGS) $(VARIANT) $(SRC) -e $(TOP); synth_ice40 -top $(TOP) -json $@'

$(BUILD)/$(PROJ).asc: $(BUILD)/$(PROJ).json $(PIN_DEF)
	$(NEXTPNR) --$(DEVICE) --package $(PACKAGE) --json $< --pcf $(PIN_DEF) --asc $@

$(BUILD)/$(PROJ).bin: $(BUILD)/$(PROJ).asc
	$(ICEPACK) $< $@

# Optional timing report with icetime (not part of every icestorm install)
rpt: $(BUILD)/$(PROJ).asc
	$(ICETIME) -d $(DEVICE) -P $(PACKAGE) -p $(PIN_DEF) -mtr $(BUILD)/$(PROJ).rpt $<

# Programming needs an OLIMEXINO-32U4 flashed as programmer (see Olimex README)
prog: $(BUILD)/$(PROJ).bin
	$(PROG) $<

# ---- Simulation (GHDL) ----
# `make sim`  runs the self-checking testbench sim/tb_top.vhd and writes the
#             waveform to waves/tb_top.ghw (WAVE=vcd for waves/tb_top.vcd).
#             Open it with `gtkwave waves/tb_top.ghw`. The signals written are
#             listed in sim/waves.opt.
# `make view` runs the same testbench with a live VGA screen (sim/vga_view.py,
#             GTK 3 or 4 via PyGObject) fed through a named pipe. No waveform.
#             It looks for a Python that has PyGObject (PYTHON first, then
#             Homebrew and system ones) and prints install steps if none has.
# USE_ADC / USE_DAC / USE_DEMOD / ADC_RISE select the same variants as the build.
# STOP_TIME=5ms ends the run early (the full self-check takes ~67 ms of
# simulated time, a few minutes). WAVE_OPT= (empty) dumps every signal.
# Works with every GHDL backend: GHDL runs inside build/sim, so the LLVM/GCC
# backends leave their executable and object files there, and that executable
# is run directly when it exists (mcode has none and uses `ghdl -r`).
SIM_DIR  = $(BUILD)/sim
SIM_SRC  = sim/sb_io.vhd $(SRC) sim/tb_top.vhd
SIM_TOP  = tb_top
SIM_FLAGS = --std=08
WAVE    ?= ghw
WAVES    = waves
WAVE_OPT ?= sim/waves.opt
STOP_TIME ?=
SIM_OPTS = --ieee-asserts=disable-at-0 $(VARIANT) \
           $(if $(STOP_TIME),--stop-time=$(STOP_TIME))
sim_run  = cd $(SIM_DIR) && if [ -x ./$(SIM_TOP) ]; then exec ./$(SIM_TOP) $(SIM_OPTS) $(1); \
           else exec $(GHDL) -r $(SIM_FLAGS) $(SIM_TOP) $(SIM_OPTS) $(1); fi

$(SIM_DIR)/$(SIM_TOP).stamp: $(SIM_SRC)
	@mkdir -p $(SIM_DIR)
	rm -f $(SIM_DIR)/$(SIM_TOP)
	cd $(SIM_DIR) && $(GHDL) -a $(SIM_FLAGS) $(abspath $(SIM_SRC))
	cd $(SIM_DIR) && $(GHDL) -e $(SIM_FLAGS) $(SIM_TOP)
	@touch $@

sim: $(SIM_DIR)/$(SIM_TOP).stamp
	@mkdir -p $(WAVES)
	$(call sim_run,$(if $(WAVE_OPT),--read-wave-opt=$(abspath $(WAVE_OPT))) \
	  --$(if $(filter vcd,$(WAVE)),vcd,wave)=$(abspath $(WAVES))/$(SIM_TOP).$(WAVE))

view: $(SIM_DIR)/$(SIM_TOP).stamp
	@py=`$(PYTHON) sim/vga_view.py --find-python` || exit 1; \
	fifo=$(abspath $(SIM_DIR))/vga.fifo; rm -f $$fifo && mkfifo $$fifo || exit 1; \
	( $(call sim_run,-gVGA_OUT=$$fifo) ) & sim=$$!; \
	"$$py" sim/vga_view.py $$fifo; view=$$?; \
	kill $$sim 2>/dev/null; wait $$sim; exit $$view

clean:
	rm -rf $(BUILD)

.PHONY: all rpt prog sim view clean
