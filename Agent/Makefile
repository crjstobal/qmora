# The programs qMora runs on a QNX 8.0 target (aarch64le): the Real-time probe
# (qmora-rt, qmora-load) and the Resilience demo (qmora-sensor, qmora-reader, qmora-guard).
# Built with qcc inside qMora's Linux build container; plain `make` works anywhere the QNX
# SDP environment is sourced. BUILD can be overridden to build outside the source folder.
CC      = qcc -Vgcc_ntoaarch64le
CFLAGS  = -Wall -O2 -g
BUILD  ?= build/aarch64le

PROGRAMS = $(BUILD)/qmora-rt $(BUILD)/qmora-load $(BUILD)/qmora-sensor $(BUILD)/qmora-reader $(BUILD)/qmora-guard

all: $(PROGRAMS)

# Extra libraries: libm for the sensor's simulated signal, libham for the HAM client.
$(BUILD)/qmora-sensor: LDLIBS = -lm
$(BUILD)/qmora-guard: LDLIBS = -lham

$(BUILD)/%: src/%.c | $(BUILD)
	$(CC) $(CFLAGS) -o $@ $< $(LDLIBS)

$(BUILD):
	mkdir -p $@

clean:
	rm -rf build

.PHONY: all clean
