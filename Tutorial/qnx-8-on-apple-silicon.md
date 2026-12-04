# Develop for QNX 8.0 on an Apple Silicon Mac, without Docker Desktop

**What you'll do:** install the QNX 8.0 SDK on a Mac with Apple silicon, build a QNX 8.0 system
image, boot it in QEMU, then compile a C program on the Mac and run it on QNX. At the end you'll
check its thread priority as QNX's real-time scheduler sees it.

**Time:** about 45 minutes, most of it downloads.

**You'll need:**
- A Mac with Apple silicon (M1 or later) running macOS 26 or later.
- [Homebrew](https://brew.sh).
- A free myQNX account with a **QNX Everywhere** license, the free non-commercial license. It
  takes about 30 minutes to arrive after you request it.
- About 8 GB of free disk space.

QNX has no host tools for macOS. The compiler (`qcc`), `mkqnximage` and the QNX Software Center
run on Linux and Windows. QNX's own guide for the Mac runs them in Docker. Here we use Apple's
`container` instead: it is free and open source, and it runs x86_64 Linux containers through
Rosetta. The QNX target itself runs in QEMU, natively on the Mac.

```
 Mac (arm64)                                     
 ├── container "qnx-sdk" (Ubuntu 22.04, amd64 via Rosetta)
 │     QNX Software Center CLI, SDP 8.0: qcc, mkqnximage
 │     sees your home folder at the same path
 └── QEMU (qemu-system-aarch64)
       QNX 8.0 for aarch64le, SSH forwarded to localhost:2222
```

> **Shortcut.** [qMora](https://github.com/crjstobal/qmora) is a free, open-source Mac app that
> does every step of this tutorial for you, then adds a project manager, a code view and live
> real-time measurements. Use this tutorial to understand what happens underneath, or to do it by
> hand. Each step below says which qMora screen does the same thing.

---

## 1. Install the tools on the Mac (5 min)

QEMU from Homebrew:

```sh
brew install qemu
```

Apple `container`: download the signed installer (`container-<version>-installer-signed.pkg`)
from [github.com/apple/container/releases](https://github.com/apple/container/releases) and open
it. Then start its services:

```sh
container system start --enable-kernel-install
```

> qMora: **Setup → Container runtime** and **Setup → QEMU**.

## 2. Create the Linux build container (5 min)

One long-lived amd64 Ubuntu container that mounts your home folder **at the same path**. Paths
then mean the same thing inside and outside the container, so you can edit on the Mac and build
inside without translating anything.

```sh
container run -d --name qnx-sdk --arch amd64 --cpus 4 --memory 6g \
  -v "$HOME:$HOME" -e HOME="$HOME" -w "$HOME" \
  docker.io/library/ubuntu:22.04 sleep infinity
```

Install what the QNX tools expect:

```sh
container exec qnx-sdk bash -c '
  apt-get update &&
  DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
    ca-certificates curl python3 make file unzip xz-utils bzip2 rsync openssh-client \
    libglib2.0-0 libfontconfig1 libxrender1 libxtst6 libxi6 locales'
```

One fix before anything else. The QNX Software Center is a Java program. It stores licenses
under the home folder listed in `/etc/passwd`, not under `$HOME`, and it refuses a symlinked
`~/.qnx`. Point root's home at your Mac home folder, so the license ends up in
`~/.qnx/license`, where `qcc` looks for it:

```sh
container exec qnx-sdk bash -c "sed -i -E 's#^(root:[^:]*:0:0:[^:]*:)[^:]*:#\1$HOME:#' /etc/passwd"
```

> qMora: **Setup → Build container**.

## 3. Install the QNX Software Center, headless (5 min)

Download the **Linux** installer of the QNX Software Center from myQNX (Downloads → QNX Software
Center → *Linux Hosts*). It's a `.run` file, for example `qnx-setup-2.0.4-...-linux.run`. Put it
in your home folder.

Install it without any windows. **Use a folder whose path has no spaces**: the installer breaks
on them.

```sh
container exec qnx-sdk bash -c '
  chmod +x ~/qnx-setup-*-linux.run &&
  ~/qnx-setup-*-linux.run force-override disable-auto-start agree-to-license-terms ~/qnx/qsc'
```

## 4. Activate your license (2 min)

The command-line client is `qnxsoftwarecenter_clt`. Keep your myQNX password out of your shell
history with `read -s`:

```sh
read "QNX_USER?myQNX email: "; read -s "QNX_PASSWORD?myQNX password: "; echo
read "QNX_LICENSE_KEY?License key (XXXX-XXXX-XXXX-XXXX-XXXX): "
container exec -e QNX_USER="$QNX_USER" -e QNX_PASSWORD="$QNX_PASSWORD" \
  -e QNX_LICENSE_KEY="$QNX_LICENSE_KEY" qnx-sdk bash -c '
  cd ~/qnx/qsc/qnxsoftwarecenter
  clt() { ./qnxsoftwarecenter_clt -myqnx.user "$QNX_USER" -myqnx.password "$QNX_PASSWORD" "$@"; }
  clt -syncLicenseKeys
  clt -addLicenseKey "$QNX_LICENSE_KEY"
  clt -listLicenseKeys'
```

(`read "VAR?prompt"` is zsh, the Mac's default shell. In bash, use `read -p "prompt" VAR`.)

**If it says "Invalid License Key":** the number on your license page may be a serial number,
not the key. The key has 24 characters in five groups (`XXXX-XXXX-XXXX-XXXX-XXXX`). If
`-syncLicenseKeys` brings nothing, the license isn't *deployed* to your account yet: open the
License Manager on myQNX, deploy it to yourself, and run the command again.

> qMora: **Setup → QNX license**. It keeps your credentials in the macOS Keychain.

## 5. Install QNX SDP 8.0 (10 to 20 min)

Same variables as step 4. The baseline is about 3.6 GB. Then add the packages a QEMU target
needs, the **virtio drivers** among them. Without them, `mkqnximage` warns
`Host file 'sbin/devb-virtio' missing` and the image boots without its disk and network.

```sh
container exec -e QNX_USER="$QNX_USER" -e QNX_PASSWORD="$QNX_PASSWORD" qnx-sdk bash -c '
  cd ~/qnx/qsc/qnxsoftwarecenter
  clt() { ./qnxsoftwarecenter_clt -myqnx.user "$QNX_USER" -myqnx.password "$QNX_PASSWORD" "$@"; }
  clt -mirror
  clt -cleanInstall -destination ~/qnx800 -installBaseline com.qnx.qnx800
  for p in com.qnx.qnx800.target.qemuvirt com.qnx.qnx800.target.driver.virtio \
           com.qnx.qnx800.target.net.devsvirtio; do
    clt -destination ~/qnx800 -installPackage "$p"
  done'
```

Check the compiler:

```sh
container exec qnx-sdk bash -c 'source ~/qnx800/qnxsdp-env.sh && qcc -V'
```

> qMora: **Setup → QNX SDP 8.0**.

## 6. Build a QNX 8.0 image for QEMU (3 min)

`mkqnximage` builds a complete, bootable QNX system: an image file system (`ifs.bin`) with the
kernel and startup code, plus a disk with the rest. Bake an SSH key into it, so you can log in
as root without a password:

```sh
mkdir -p ~/qnx/target ~/.ssh
[ -f ~/.ssh/qnx_ed25519 ] || ssh-keygen -q -t ed25519 -N "" -f ~/.ssh/qnx_ed25519
container exec qnx-sdk bash -c '
  source ~/qnx800/qnxsdp-env.sh && cd ~/qnx/target &&
  mkqnximage --type=qemu --arch=aarch64le --hostname=qnx-mac --ssh-ident=$HOME/.ssh/qnx_ed25519.pub'
ls ~/qnx/target/output
```

You get `ifs.bin`, `disk-qemu` and `disk-qemu.vmdk`, among others.

> qMora: **Targets → +** (choose 1, 2 or 4 CPUs and the memory).

## 7. Boot QNX in QEMU on the Mac (1 min)

`mkqnximage` also writes a `runimage` script, but it expects Linux networking (a bridge). On
the Mac, call QEMU directly, with user-mode networking that forwards the target's SSH port to
`localhost:2222`:

```sh
cd ~/qnx/target/output
qemu-system-aarch64 \
  -machine virt,gic-version=2 -cpu cortex-a57 -smp 2 -m 1G \
  -kernel ifs.bin \
  -drive file=disk-qemu,format=raw,if=none,id=drv0 -device virtio-blk-device,drive=drv0 \
  -netdev user,id=net0,hostfwd=tcp:127.0.0.1:2222-:22 -device virtio-net-device,netdev=net0 \
  -object rng-random,filename=/dev/urandom,id=rng0 -device virtio-rng-device,rng=rng0 \
  -display none -serial stdio -monitor none
```

QNX boots in a few seconds and prints its console in the terminal. In a second terminal:

```sh
ssh -i ~/.ssh/qnx_ed25519 -p 2222 -o StrictHostKeyChecking=no root@localhost uname -a
# QNX qnx-mac 8.0.0 ... QEMU_virt aarch64le
```

To stop the target, run `shutdown` over SSH, or press `Ctrl-C` in the QEMU terminal.

Three traps hide in that command line:

1. **`gic-version=2` and no `-accel hvf`.** Apple's hardware virtualization (hvf) only gives
   QEMU a GICv3 interrupt controller, and QNX's QEMU startup code stops on it
   (`ASSERT ... use_memory_mapped_callouts` in `gic_v3.c`). So the target runs under QEMU's
   software emulation (TCG). That's fast enough to build and run programs, and it boots in
   seconds. Timing is another matter: the guest's timers are irregular under emulation, so
   don't benchmark timer accuracy there (step 9 measures something that holds up).
   (QNX can run under hvf with a patched QEMU 11.2: qMora's repository has the patch and the
   explanation in `Patches/`. It responds in 1 to 3 µs instead of about 30.)
2. **`virt`, not `virt-4.2`.** Recent QEMU releases no longer have the versioned machine that
   older instructions use.
3. **The raw `disk-qemu`, not `disk-qemu.vmdk`.** The `.vmdk` is a 512-byte descriptor that
   points at the raw disk. QEMU appends a line to it on every boot, and after a few dozen boots
   the line that points at the data no longer fits: the target stops booting with a confusing
   error. Booting the raw file with `format=raw` avoids that for good.

> qMora: **Targets → Start**. It also waits until SSH answers before calling the target ready.

## 8. Compile on the Mac, run on QNX (5 min)

Save this as `~/qnx/hello/hello.c`. It prints things only QNX can answer: the CPUs listed in the
*system page* (QNX's read-only description of the hardware), the thread's priority and
scheduling policy, and the clock tick.

```c
#include <pthread.h>
#include <sched.h>
#include <stdio.h>
#include <sys/syspage.h>
#include <sys/utsname.h>
#include <time.h>
#include <unistd.h>

int main(void) {
    struct utsname system;
    uname(&system);
    printf("Hello from %s %s on %s\n", system.sysname, system.release, system.machine);
    printf("CPUs in the system page: %d\n", _syspage_ptr->num_cpu);

    int policy;
    struct sched_param param;
    pthread_getschedparam(pthread_self(), &policy, &param);
    printf("PID %d, priority %d, %s scheduling\n", getpid(), param.sched_priority,
           policy == SCHED_FIFO ? "FIFO" : policy == SCHED_RR ? "round-robin" : "other");

    struct timespec tick;
    clock_getres(CLOCK_MONOTONIC, &tick);
    printf("Clock tick: %ld us\n", tick.tv_nsec / 1000);
    return 0;
}
```

Compile it in the container for 64-bit ARM QNX (`gcc_ntoaarch64le`). Copy it to the target and
run it:

```sh
container exec qnx-sdk bash -c '
  source ~/qnx800/qnxsdp-env.sh && cd ~/qnx/hello &&
  qcc -Vgcc_ntoaarch64le -Wall -O2 -o hello hello.c && file hello'
scp -i ~/.ssh/qnx_ed25519 -P 2222 ~/qnx/hello/hello root@localhost:
ssh -i ~/.ssh/qnx_ed25519 -p 2222 root@localhost ./hello
```

```
Hello from QNX 8.0.0 on QEMU_virt
CPUs in the system page: 2
PID 212996124, priority 10, round-robin scheduling
Clock tick: 1000 us
```

Priority 10 with round-robin is QNX's default for a program you start from a shell.

> qMora: **Projects** builds and runs with ⌘R. **Code** explains each QNX call in the file
> (`_syspage_ptr`, `pthread_getschedparam`...).

## 9. See QNX's scheduler at work (5 min)

QNX runs the highest-priority thread that is ready, always. Priorities go from 1 to 255.
`on -p` starts a program at a given priority:

```sh
ssh -i ~/.ssh/qnx_ed25519 -p 2222 root@localhost 'on -p 63f ./hello'
# PID ..., priority 63, FIFO scheduling
```

The `f` asks for FIFO scheduling: a FIFO thread keeps the CPU until it blocks or something of
higher priority needs it. That's how you give a control loop its guarantee.

`pidin` shows every thread on the system with its priority. The letter after the number is the
policy: `f` FIFO, `r` round-robin, `i` the kernel's interrupt threads.

```sh
ssh -i ~/.ssh/qnx_ed25519 -p 2222 root@localhost 'pidin -F "%a %b %N %p %J" | head -8'
```

```
     pid tid name               prio STATE
       1   1 procnto-smp-instr    0f READY
       1   2 procnto-smp-instr    0f RUNNING
       1   3 procnto-smp-instr  255i INTR
       1   5 procnto-smp-instr  254i INTR
```

Process 1 is the microkernel: one idle thread per CPU at priority 0, and its interrupt and clock
threads at 255 and 254. Everything else, drivers included, is an ordinary process with threads
like yours. That's the microkernel design: a driver that crashes is just a process that died.

A real-time system has to keep its promise under load. You can see that with two shells.
In the first, keep every CPU busy at priority 9 (one `on` per CPU):

```sh
ssh -i ~/.ssh/qnx_ed25519 -p 2222 root@localhost \
  'on -p 9r sh -c "while :; do :; done" & on -p 9r sh -c "while :; do :; done" & sleep 15; kill $(jobs -p)'
```

In the second, while that runs, start `hello` at priority 63 and then at 8, with the time after each:

```sh
ssh -i ~/.ssh/qnx_ed25519 -p 2222 root@localhost \
  'on -p 63f ./hello | grep PID; date +%T; on -p 8r ./hello | grep PID; date +%T'
```

```
PID 213692447, priority 63, FIFO scheduling
17:42:10
PID 213721119, priority 8, round-robin scheduling
17:42:22
```

At priority 63 it answers immediately. At 8, below the load, it waited 12 seconds: until the
load stopped.
QNX doesn't share the CPU out of fairness: it gives it to the most important thread. (Keep the
load below 10: at 10 it would also starve `sshd` and you'd lose your SSH session.)

> qMora: **Real-time** runs this experiment with a proper probe. A sensor thread wakes a
> control loop with pulses, and the probe measures the response latency with `ClockCycles` at
> priority 63, at 9 and at 8, while every CPU is loaded. It charts the results and shows the
> thread table live.

## What you've done

- Installed QNX SDP 8.0 on an Apple silicon Mac without Docker Desktop, in an amd64 Linux
  container run by Apple `container` through Rosetta.
- Activated a QNX Everywhere license headless, with the Software Center CLI.
- Built a QNX 8.0 aarch64 image with `mkqnximage` and booted it in QEMU on macOS, avoiding
  the GICv3/hvf, `virt-4.2` and `.vmdk` traps.
- Cross-compiled with `qcc`, ran it on QNX, and watched priorities decide who gets the CPU.

## Where to go next

- QNX's own guide for the Mac, with Docker:
  [How to use macOS to develop for QNX](https://qnx.software/en/blog/2026/how-to-use-macos-to-develop-for-qnx).
- The official samples, many of which run in this QEMU target:
  [gitlab.com/qnx](https://gitlab.com/qnx) and [github.com/qnx](https://github.com/qnx).
- [qMora](https://github.com/crjstobal/qmora). It turns this tutorial into one button. Then it
  adds a gallery of the official samples, an MCP server so AI coding assistants can build and
  run on your QNX target, a resilience demo with QNX's High Availability Manager, and an iPhone
  app that watches a target live.

*qMora is an independent project, not affiliated with or endorsed by QNX or BlackBerry. QNX is a
trademark of BlackBerry Limited.*
