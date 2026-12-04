# QEMU patch: QNX 8.0 with hardware acceleration (hvf) on Apple silicon

Stock QEMU on a Mac can only run QNX 8.0 (aarch64le, `mkqnximage --type=qemu`) with software
emulation (TCG). With the patch in this folder, QNX boots under Apple's Hypervisor.framework
(`-accel hvf`) with 1, 2 or 4 CPUs, at near native speed and with accurate timers.

qMora uses the patched QEMU automatically when it finds it at
`~/.qmora/qemu-hvf/bin/qemu-system-aarch64`, and falls back to Homebrew's QEMU with TCG when
it does not. The line under a target's name says which one is in use.

## Build it

In qMora: Home, step **Hardware acceleration**, Build. Or from a terminal:

    Patches/build-qemu.sh

It clones QEMU v11.2.0-rc3, applies `qemu-11.2.0-rc3-hvf-qnx.patch`, builds only the aarch64
system emulator and copies it to `~/.qmora/qemu-hvf/bin/`. About ten minutes. It needs the
Xcode command line tools, Homebrew's `qemu` (for its libraries), `ninja`, `pkgconf` and `python`
(the step in qMora installs those three).

To go back to emulation without removing it:
`defaults write com.servikaki.qmora useHardwareAcceleration -bool NO`.

## Command line

    qemu-system-aarch64 -accel hvf,kernel-irqchip=off -machine virt,gic-version=3 -cpu host \
      -smp 2 -m 1G -kernel output/ifs.bin \
      -drive file=output/disk-qemu,format=raw,if=none,id=drv0 -device virtio-blk-device,drive=drv0 \
      -netdev user,id=net0,hostfwd=tcp:127.0.0.1:2222-:22 -device virtio-net-device,netdev=net0 \
      -object rng-random,filename=/dev/urandom,id=rng0 -device virtio-rng-device,rng=rng0 \
      -display none -serial stdio -monitor none

`kernel-irqchip=off` matters: see "Why not Apple's in-kernel GIC" below. QEMU 11.2 turns it
on by default for the newest `virt` machine.

## Why QNX does not boot under hvf with stock QEMU

1. **No GICv2 under hvf, and QNX needs to be told the GICv3 has system registers.** hvf only
   offers a GICv3. QNX's `startup-qemu-virt` reads `ID_AA64PFR0_EL1.GIC` to choose between the
   system-register CPU interface (ICC_*) and a memory-mapped one. Apple's CPUs have no GIC, so
   the field reads 0, QNX picks the memory-mapped interface, which a GICv3 does not have, and
   asserts: `gic_v3.c:966 ASSERT((use_memory_mapped_callouts == 0) || (gicc_paddr_base != ~0))`.
   QEMU 11.2 sets the field with `kernel-irqchip=on` (commit e0c49c0d8a) but not with QEMU's
   own GICv3.
2. **MMIO without a valid syndrome.** QNX's startup programs the GIC with post-indexed stores
   (`str w3, [x0], #4`). For loads and stores with writeback the CPU reports no access size
   or register (ISV=0), and QEMU's hvf backend asserts.
3. **Late timer ticks when the guest idles.** When a vCPU halts in WFI, QEMU arms a timer in
   its main loop for the guest's next timer deadline. On macOS that loop's `poll()` has
   millisecond resolution, so a 1 kHz periodic timer in an idle guest delivered about 400
   ticks per second instead of 1000.

4. **Latency spikes from the host scheduler.** At the default priority macOS preempts a vCPU
   thread now and then for a fraction of a millisecond, sometimes for several: a real-time
   guest sees those as missed deadlines that are not its own.

## What the patch does

Changes 1 to 3 are in `target/arm/hvf/hvf.c`, change 4 in `accel/hvf/hvf-accel-ops.c`:

1. **Advertises the GIC system-register interface** in `ID_AA64PFR0_EL1` also with
   `kernel-irqchip=off, gic-version=3`, where QEMU emulates the ICC registers. The
   environment variable `QEMU_HVF_NO_GIC_SYSREG` turns this off.
2. **Emulates MMIO accesses without ISV**: decodes LDR/STR with pre- or post-index writeback
   and LDP/STP, performs the access and updates the base register.
3. **Waits for near timer deadlines on the vCPU thread.** If the guest's virtual timer is due
   within 100 ms when it executes WFI, the vCPU thread sleeps in `pselect()` (nanosecond
   timeout, ended at once by the kick signal) instead of halting and relying on the main loop.

4. **Runs vCPU threads with the Mach time-constraint (real-time) policy**, the one audio
   threads use. `QEMU_HVF_VCPU_SCHED=qos` uses only `QOS_CLASS_USER_INTERACTIVE` and
   `QEMU_HVF_VCPU_SCHED=default` leaves the threads alone. Measured over 60 s with both CPUs
   saturated and the control loop at priority 63, on a Mac busy with other apps:

   | vCPU threads | Average | Worst | Seconds with a response over 100 µs |
   |---|---|---|---|
   | default | 1.8 µs | 770 µs | 32 of 60 |
   | qos | 1.3 µs | 1.9 ms | 11 of 60 |
   | realtime | 0.6 µs | 10 µs | 0 of 60 |

   A guest with as many busy vCPUs as the Mac has performance cores can slow the Mac down:
   keep targets at 4 CPUs or fewer, or use `qos`.

## Why not Apple's in-kernel GIC (`kernel-irqchip=on`)

QNX's interrupt mask callout for PPIs (`interrupt_mask_gic_v3_ppi`) writes `GICR_ICENABLER0`
and then loops while bit 3 of the register at offset 0 of the redistributor's **SGI frame** is
set. That offset is reserved (the RWP bit it means to poll lives in `GICR_CTLR`, in the RD
frame). QEMU's GICv3 reads reserved registers as zero, so the loop ends. Apple's in-kernel
GIC answers that read without leaving the kernel and with bit 3 set, so the first interrupt
mask in `procnto` spins forever. The no-ISV stores of the startup would also need routing to
`hv_gic_set_distributor_reg` / `hv_gic_set_redistributor_reg`. With QEMU's own GICv3 neither
is a problem.

## Measurements (2026-12-03, M1 Max, macOS 27, 2 CPUs)

`qmora-rt` (a sensor thread at priority 200 fires every millisecond; a control loop answers;
the latency is measured with `ClockCycles()`):

| Control loop | TCG, stock QEMU 11.1 | hvf, patched QEMU 11.2-rc3 |
|---|---|---|
| Priority 63, idle | about 30 µs average | 2 µs average, 34 µs worst |
| Priority 63, both CPUs saturated at priority 9 | about 30 µs average, under 0.2 ms worst | 1 µs average, 7 to 16 µs worst |
| Priority 9, same as the load | 1 to 2 ms average, 5 to 30 ms worst | about 0.9 ms average, 7 ms worst, half the deadlines missed |
| 1 kHz timer in an idle guest | about 430 ticks/s | 1000 ticks/s |

The hvf column is qMora's Real-time experiment (8 s per setting). The guest's clock stays in
step with the host.

## Status

- Boots to SSH with `-smp 1`, `2` and `4`.
- Not proposed upstream as a patch: this patch was written with an AI coding assistant, and
  QEMU's contribution policy (`docs/devel/code-provenance.rst`) declines patches that include
  AI-generated content. The three QEMU problems above (1 to 3) go to QEMU's issue tracker as
  bug reports instead, so QEMU's developers can fix them in their own code.
