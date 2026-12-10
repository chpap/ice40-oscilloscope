# Build flow follows the Olimex iCE40HX8K-EVB demo:
#   yosys -> nextpnr-ice40 -> icepack (+ icetime report), program with iceprogduino.
# Tool names can be overridden, e.g. `make YOSYS=yowasp-yosys NEXTPNR=yowasp-nextpnr-ice40 ICEPACK=yowasp-icepack`.

PROJ    = scope
TOP     = top
PIN_DEF = board/ice40hx8k-evb.pcf
DEVICE  = hx8k
PACKAGE = ct256
SRC     = $(wildcard rtl/*.v)
BUILD   = build

YOSYS   ?= yosys
NEXTPNR ?= nextpnr-ice40
ICEPACK ?= icepack
ICETIME ?= icetime
PROG    ?= iceprogduino

all: $(BUILD)/$(PROJ).bin

$(BUILD)/$(PROJ).json: $(SRC)
	@mkdir -p $(BUILD)
	$(YOSYS) -q -l $(BUILD)/yosys.log -p 'synth_ice40 -top $(TOP) -json $@' $(SRC)

$(BUILD)/$(PROJ).asc: $(BUILD)/$(PROJ).json $(PIN_DEF)
	$(NEXTPNR) --$(DEVICE) --package $(PACKAGE) --json $< --pcf $(PIN_DEF) --asc $@

$(BUILD)/$(PROJ).bin: $(BUILD)/$(PROJ).asc
	$(ICEPACK) $< $@

# Optional timing report with icetime (not part of every icestorm install)
rpt: $(BUILD)/$(PROJ).asc
	$(ICETIME) -d $(DEVICE) -P $(PACKAGE) -p $(PIN_DEF) -mtr $(BUILD)/$(PROJ).rpt $<

# Programming needs an OLIMEXINO-32U4 flashed as programmer (see Olimex README)
prog: $(BUILD)/$(PROJ).bin
	sudo $(PROG) $<

clean:
	rm -rf $(BUILD)

.PHONY: all rpt prog clean
