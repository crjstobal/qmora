# QEMU patches: QNX 8.0 with hardware acceleration (hvf) on Apple silicon

Work in progress. qMora runs its targets with QEMU's software emulation (TCG) today.
These notes and the patch record how far QNX 8.0 gets under Apple's Hypervisor.framework.

Base: QEMU v11.2.0-rc3, which already advertises the GIC system-register interface in
`ID_AA64PFR0_EL1` with `-accel hvf,kernel-irqchip=on` (commit e0c49c0d8a). QEMU 11.1.x does
not, and QNX's `startup-qemu-virt` then asserts in `gic_v3.c` (it falls back to a
memory-mapped GIC CPU interface that a GICv3 does not have).

`qemu-11.2.0-rc3-hvf-qnx.patch` adds:

1. **MMIO without a valid ISV.** QNX's startup programs the GIC with post-indexed stores
   (`str w3, [x0], #4`). The CPU reports no access size or register for those, and QEMU's
   hvf backend asserts. The patch decodes LDR/STR with pre/post-index writeback and LDP/STP
   and performs the access.
2. **GIC system registers with QEMU's own GICv3.** Advertises `ID_AA64PFR0_EL1.GIC` also
   with `kernel-irqchip=off, gic-version=3`, where QEMU emulates the ICC registers.

Command line tried:

    qemu-system-aarch64 -accel hvf -machine virt,gic-version=3 -cpu host -smp 1 -m 1G ...

## Status (2026-12-03)

- With both changes, `startup-qemu-virt` completes under hvf (verbose output shows the GICv3,
  the 24 MHz generic timer, virtual timer interrupt 27) and jumps to `procnto`.
- The kernel then spends its time masking interrupt 27 (the virtual timer) in the GIC mask
  callout and never reaches the boot script: most likely an interrupt storm in how hvf's
  virtual timer handling and QNX's clock handling interact. Not solved yet.
- With more than one CPU, startup asserts `gicr_index < gicr_index_limit` (gic_v3.c:1366):
  it does not find the redistributor of CPU 1 (to investigate: MPIDR versus GICR_TYPER
  affinity under hvf).
- With `kernel-irqchip=on` (Apple's in-kernel GIC), the no-ISV stores still exit to QEMU, and
  emulating them against QEMU's address space does not reach Apple's GIC: they would have
  to go through `hv_gic_set_distributor_reg` / `hv_gic_set_redistributor_reg`.
