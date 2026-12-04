---
name: qnx-qmora
description: Develop for QNX 8.0 on a Mac through qMora's MCP tools. Use whenever the user works on QNX, Neutrino, a QNX target or QEMU image, qcc, message passing (MsgSend, MsgReceive, pulses), resource managers, QNX priorities or real-time behaviour, or asks to build, run, debug or measure something on QNX.
---

# QNX 8.0 with qMora

qMora is a Mac app that installs the QNX SDP 8.0, runs QNX targets in QEMU (64-bit ARM,
`aarch64le`) and builds with the SDP's `qcc` inside a Linux container. Its MCP server,
`qmora`, gives you the same abilities. Projects live in `~/Developer/qMora/<project>`;
each is a normal folder the user can open in any editor.

## Work loop

1. `qnx_status` first: is the SDP installed, which targets exist and run, which projects.
2. Before using a QNX API you are not sure of, `search_qnx_docs` (then `read_qnx_doc`).
   The index is QNX's own documentation for the installed SDP. Prefer it over memory:
   QNX is POSIX, but it is not Linux.
3. Edit the project's files directly, then `build_project`. Fix compiler errors from its output.
4. `run_project` builds, boots the project's target if needed, copies the programs and runs
   the project's `run.sh` on the target. Keep `run.sh` short and finite: it must end.
5. Inspect with `run_on_target` (`pidin`, `sloginfo`, `ls /dev`, `use <program>`) and
   `list_threads`. For real-time questions, `measure_latency` gives numbers, not opinions.

## QNX is not Linux: facts that matter

- **Build**: `qcc -Vgcc_ntoaarch64le` (C) or `q++ -Vgcc_ntoaarch64le_cxx` (C++). Sockets need
  `-lsocket`. Recursive QNX makefiles (`common.mk`, `nto/` folders) take `CPULIST=aarch64`.
- **Missing Linux APIs**: no `epoll`, `eventfd`, `inotify`, `signalfd`, `/proc/<pid>/status`
  text files. Use message passing, pulses, `select`/`poll`, `ionotify`, or a resource manager.
- **Message passing** is the native IPC: `ChannelCreate` / `name_attach` on the server,
  `ConnectAttach` / `name_open` on the client, `MsgSend` blocks until `MsgReply`. The server
  thread runs at the client's priority while it handles the message (priority inheritance);
  `_NTO_CHF_FIXED_PRIORITY` turns that off.
- **Pulses** (`MsgSendPulse`, `SIGEV_PULSE_INIT` for timers) never block the sender. A thread
  receiving a pulse runs at the pulse's priority, not its own.
- **Resource managers** are processes that own a path such as `/dev/foo`: `resmgr_attach`,
  `iofunc_func_init`, `dispatch_block` / `dispatch_handler`. Include `<sys/iofunc.h>` before
  `<sys/dispatch.h>`. Drivers and file systems are built this way.
- **Priorities** go from 1 to 255; programs start at 10, round-robin. The highest-priority
  ready thread always runs. `SCHED_FIFO` runs until it blocks; `SCHED_RR` shares time slices
  (4 clock ticks) with equal priorities. Set a thread's priority before it starts with
  `pthread_attr_setinheritsched(&attr, PTHREAD_EXPLICIT_SCHED)`.
- **Timers** fire on clock ticks (1 ms by default; `ClockPeriod` cannot change it on QNX 8).
  Use `ClockCycles()` and `SYSPAGE_ENTRY(qtime)->cycles_per_sec` for fine timestamps.
- **Shell tools**: `pidin` (processes, threads, priorities: `pidin -F "%a %b %N %h %p %J"`),
  `slay <name>` (kill by name; its exit status is the number of processes stopped, so a
  successful `slay` returns non-zero; add `; true` in scripts), `sloginfo` (system log),
  `use <program>` (built-in usage), `on -p <prio> <cmd>` (run at a priority).
- **Shared libraries** next to a program: `LD_LIBRARY_PATH=$PWD ./program`.

## The emulated target

Targets run in QEMU on Apple silicon. With qMora's patched QEMU (`Patches/build-qemu.sh` in
qMora's repository) they are hardware-accelerated virtual machines and timing is close to a
real board; with the stock QEMU from Homebrew they are emulated: correct, but slower, with
higher and noisier timing numbers. `measure_latency` says which one is in use. Either way,
compare settings with each other (different priorities, with and without `load`) instead of
quoting absolute microseconds as hardware performance. There is no display, camera or GPIO
on the emulator: samples that need them build here but run on real hardware.
