# Message Passing

Two processes talk the native QNX way.

- `server` registers a name with `name_attach("qmora-echo")` and waits in `MsgReceive()`.
- `client` finds it with `name_open()` and calls `MsgSend()`.
- The client stays blocked until the server calls `MsgReply()`. No queues, no polling: the
  kernel copies the message straight from one process to the other.

This is how everything in QNX communicates. `open()`, `read()` and `write()` on a file are
messages to the process that owns that file (see the Resource Manager template).

## What the output shows

```
client priority | server ran at | round trip (us): avg   min   max
             10 |            10 |  ...
             40 |            40 |  ...
```

**Priority inheritance.** The server itself starts at priority 10, yet while it handles a
message from a priority-40 client its thread runs at 40. An urgent client is never stuck
behind a server busy with less urgent work. That is a guarantee a real-time system needs.

The round trip is measured with `ClockCycles()`, the CPU cycle counter. Under QEMU emulation
the numbers are much higher than on real hardware; compare the minimum, not the maximum.

## Try next

- Start a busy loop at priority 20 on the target (`on -p 20 sh -c 'while :; do :; done' &`)
  and run `./client` again: the priority-25 and 40 rows barely change, the priority-10 row does.
- Run `pidin -p server` while the client runs to see the server's thread priority change.
