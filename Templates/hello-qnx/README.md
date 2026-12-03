# Hello QNX

The smallest useful QNX program. It asks the system about itself and prints:

- the OS name, version and host name (`uname`);
- how many CPUs the **system page** lists. The system page is a read-only table that the QNX
  startup code fills in with the hardware it found; every process can read it through
  `_syspage_ptr`;
- the priority and scheduling policy of its main thread. QNX has 255 priorities and runs the
  highest-priority ready thread first, always: that is what makes it a real-time OS;
- the length of a clock tick.

## How it is built

`qcc` is the QNX compiler driver. `qcc -Vgcc_ntoaarch64le` builds for QNX on 64-bit ARM,
from a Linux or Windows host. qMora runs `make` inside its Linux build container, so the
same command works on a Mac.

## Try next

- Run it on a target with 1 CPU and on one with 4: the system page changes.
- Run it from the target's terminal with `on -p 30 ./hello` to start it at priority 30.
