# The programs qMora's Real-time view runs on a QNX 8.0 target (aarch64le).
# Built with qcc inside qMora's Linux build container; plain `make` works anywhere the QNX
# SDP environment is sourced. BUILD can be overridden to build outside the source folder.
CC      = qcc -Vgcc_ntoaarch64le
CFLAGS  = -Wall -O2 -g
BUILD  ?= build/aarch64le

PROGRAMS = $(BUILD)/qmora-rt $(BUILD)/qmora-load

all: $(PROGRAMS)

$(BUILD)/%: src/%.c | $(BUILD)
	$(CC) $(CFLAGS) -o $@ $<

$(BUILD):
	mkdir -p $@

clean:
	rm -rf build

.PHONY: all clean
