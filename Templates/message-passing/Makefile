# Builds for QNX 8.0 on 64-bit ARM (aarch64le) with qcc, the QNX compiler driver.
# qMora runs this inside its Linux build container, where the QNX SDP lives.
CC      = qcc -Vgcc_ntoaarch64le
CFLAGS  = -Wall -O2 -g
BUILD   = build/aarch64le
HEADERS = $(wildcard src/*.h)

PROGRAMS = $(BUILD)/server $(BUILD)/client

all: $(PROGRAMS)

$(BUILD)/%: src/%.c $(HEADERS) | $(BUILD)
	$(CC) $(CFLAGS) -o $@ $<

$(BUILD):
	mkdir -p $@

clean:
	rm -rf build

.PHONY: all clean
