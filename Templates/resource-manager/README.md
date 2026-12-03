# Resource Manager

A resource manager is a process that owns part of the path name space, here `/dev/qmora`.
On QNX, drivers, file systems and the network stack are all resource managers: ordinary
processes, not code inside the kernel.

When a program opens `/dev/qmora`, the QNX process manager sends the `open()`, `read()` and
`write()` calls to `qmora_dev` as messages. `qmora_dev` answers them in `io_read()` and
`io_write()`; everything else (permissions, `stat`, `close`) comes from the default
`iofunc_*` handlers.

## What the output shows

- `ls -l /dev/qmora` lists a character device, served by a process you just compiled.
- `cat /dev/qmora` reads the stored text and counts the read.
- `echo ... > /dev/qmora` replaces the text.
- When the process stops, `/dev/qmora` disappears, and nothing else is affected. A crashing
  driver on QNX takes down its own process, not the system.

## Gotcha

Include `<sys/iofunc.h>` **before** `<sys/dispatch.h>`. Otherwise `RESMGR_OCB_T` stays `void`
and accessing `ocb->offset` does not compile.

## Try next

- `kill -9` the driver while a `cat /dev/qmora` loop runs, then start it again.
- Add an `io_devctl()` handler to accept commands, like a real driver.
