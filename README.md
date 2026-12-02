# qMora

A native macOS app for developing software for **QNX 8.0** on Apple Silicon: from a clean Mac
to a QNX target running in QEMU, then build, run and watch your threads in real time.

> Work in progress for the QNX Global Hackathon (2026-12-15).
> Not affiliated with or endorsed by BlackBerry Limited. QNX is a trademark of BlackBerry Limited.

## Why
QNX SDP 8.0 has no macOS host tools. The official path on a Mac is Docker Desktop plus manual
per-project Makefile edits and `scp`/`ssh` to deploy. This app automates that, natively.

## Planned
- **Setup**: detect and install everything needed (QNX license, SDP 8.0, Linux host tools in an
  Apple `container`, QEMU) with one button.
- **Targets**: boot and stop QNX 8.0 in QEMU with Apple Silicon acceleration.
- **Projects**: build and run on the target with one shortcut.
- **Real-time**: live threads, priorities and latencies from the target.

## Build
Requires macOS 26+, Xcode 26+, [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
xcodegen generate
open qMora.xcodeproj
```

## License
MIT
