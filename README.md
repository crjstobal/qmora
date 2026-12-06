# qMora

**A native Mac app for QNX 8.0 development.** Download a DMG, press one button, and about eight
minutes later a QNX 8.0 target is running on your Apple Silicon Mac. Then create projects from
templates or QNX's official samples, edit them with real QNX diagnostics, build them with `qcc`,
run and debug them on the target, measure real-time latency, record kernel traces, and let your
AI coding assistant do the same through an MCP server.

[Download qMora (DMG, signed and notarized)](https://github.com/crjstobal/qmora/releases/latest) ·
[2-minute demo video](https://cdn.javi.link/blog/qmora/qmora-demo-1080p.mp4) ·
[Tutorial: QNX 8.0 on an Apple Silicon Mac](https://javi.link/qnx-8-on-apple-silicon-mac/)

> Built for the QNX Global Hackathon 2026, from 2026-12-03.
> qMora is an independent project, not affiliated with or endorsed by QNX or BlackBerry Limited.
> QNX is a trademark of BlackBerry Limited.

## Why

QNX SDP 8.0 has no macOS host tools. The official path on a Mac is Docker Desktop, a Linux
image, hand-edited Makefiles and `scp`/`ssh` to deploy. qMora does all of that natively, in one
app, and adds what you need to work on a real-time OS: priorities, latencies and kernel events
you can see.

## What it does

| Area | What you get |
|---|---|
| **Setup** | Checks the Mac and installs everything, in order, with the log on screen: Apple `container` and QEMU, an amd64 Linux container for QNX's tools, the QNX Software Center (headless), your QNX Everywhere license (credentials in the Keychain), QNX SDP 8.0 and a first QEMU target image. Optional: a patched QEMU that boots QNX with Apple's hardware virtualization (hvf). |
| **Targets** | QNX 8.0 systems emulated by QEMU (aarch64le), built with `mkqnximage`. Choose CPUs and memory, start, stop, open a root terminal, see the boot console and live process, thread and CPU counts. Several can run at once. |
| **Projects** | Templates (Hello QNX, Message Passing, Resource Manager) and a gallery of 49 official QNX samples from github.com/qnx and gitlab.com/qnx, each with a recipe to build and run it. |
| **Editor** | Syntax highlighting, `clangd` against the SDP's own headers (real QNX diagnostics), and a "QNX in this file" inspector that explains every QNX-specific call. Build (`qcc` in the container), Run on the target, and **Debug** with breakpoints (`pdebug` on the target, `ntoaarch64-gdb` from the SDP). |
| **Lab** | **Real-time:** a control loop's response latency with and without CPU load, at three priorities. **Resilience:** crash a driver (a resource manager) and watch `ham` restart it while every other process keeps running. **Kernel Trace:** record with `tracelogger` and read every thread switch, pulse and interrupt on a timeline. |
| **QNX Docs** | The SDP's 5,119 documentation pages indexed on your Mac, searchable by keyword and by meaning (SQLite FTS5 + Apple's on-device embeddings). Built from your own SDP; nothing is redistributed. |
| **AI Assistants** | `qmora-mcp`, an MCP server with 12 tools (start targets, create, build and run projects, run commands, read threads and priorities, measure latency, search the docs), one-click connection for Claude Code, Codex, Cursor, VS Code, Windsurf, Gemini CLI, Claude Desktop and Zed, and a skill that explains how QNX differs from Linux. |

## Where QNX 8.0 is used (for reviewers)

qMora is a host tool, but a lot of it runs on QNX 8.0 itself, and uses QNX on purpose:

| On the target | QNX features | File |
|---|---|---|
| `qmora-rt`, the latency probe | Threads at fixed priorities (sensor 200, control loop 63 `SCHED_FIFO`, reporter 12), channels and **pulses** (`ChannelCreate`, `MsgSendPulse`, `MsgReceivePulse`), `ClockCycles()` | [`Agent/src/qmora-rt.c`](Agent/src/qmora-rt.c) |
| `qmora-load`, the "AI model" hogging every CPU | One busy thread per CPU at priority 9, below the control loop | [`Agent/src/qmora-load.c`](Agent/src/qmora-load.c) |
| `qmora-sensor`, a driver | A **resource manager** serving `/dev/qmora-sensor` (`resmgr_attach`, `iofunc` handlers) | [`Agent/src/qmora-sensor.c`](Agent/src/qmora-sensor.c) |
| `qmora-guard` | The **High Availability Manager**: `ham_attach`, `CONDDEATH`, `ham_action_restart` | [`Agent/src/qmora-guard.c`](Agent/src/qmora-guard.c) |
| `qmora-reader` | A client of that driver that notices every restart; results to `/dev/shmem` | [`Agent/src/qmora-reader.c`](Agent/src/qmora-reader.c) |
| `qmora-status` | Every process and thread through `/proc` and `devctl` (`DCMD_PROC_INFO`, `DCMD_PROC_TIDSTATUS`), CPU load from the kernel's idle threads | [`Agent/src/qmora-status.c`](Agent/src/qmora-status.c) |
| Project templates | Message passing (`name_attach`, `MsgSend`, `MsgReceive`, `MsgReply`, priority inheritance), a resource manager, the system page | [`Templates/`](Templates) |

On the host side: the QEMU patch that makes QNX 8.0 boot under hvf ([`Patches/`](Patches)), the
headless install of the Software Center and SDP ([`App/Setup/`](App/Setup)), image building
with `mkqnximage` ([`App/Targets/`](App/Targets)), `tracelogger` and `traceprinter`
([`App/Trace/`](App/Trace)), and the debugger over `pdebug` ([`App/Debugger/`](App/Debugger)).

## Build and run

**Tested with:** QNX SDP 8.0 (`com.qnx.qnx800`, QNX Everywhere license), target **QEMU
`virt`, aarch64le** built with `mkqnximage --type=qemu --arch=aarch64le`, toolchain **`qcc
-Vgcc_ntoaarch64le`** from the SDP, run inside an Ubuntu 22.04 amd64 container (Apple `container`
1.7, Rosetta). QEMU 11.1 (Homebrew, software emulation) or QEMU 11.2.0-rc3 with
[`Patches/`](Patches) (hardware acceleration). Mac: Apple Silicon, macOS 26 or later.

### Use the app

1. Download `qMora-<version>.dmg` from [Releases](https://github.com/crjstobal/qmora/releases/latest)
   and drag qMora to Applications.
2. Get a free QNX Everywhere license at [qnx.com/getqnx](https://www.qnx.com/getqnx).
3. Open qMora, go to **Setup** and press **Install All**. It asks for your myQNX account once.
4. Open **Targets** and press **Start**, then create a project and press **Run** (⌘R).

### Build the app from source

Requires Xcode 26+ and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
xcodegen generate
open qMora.xcodeproj        # scheme qMora, then Run
```

Command line:

```sh
xcodebuild -project qMora.xcodeproj -scheme qMora -configuration Release \
  -skipPackagePluginValidation build
```

### Build the QNX programs by hand

With the QNX SDP 8.0 environment sourced (`source ~/qnx800/qnxsdp-env.sh`, inside the Linux
container qMora creates, or on any Linux or Windows host with the SDP):

```sh
make -C Agent                       # -> Agent/build/aarch64le/qmora-rt, qmora-sensor, ...
scp -P 2222 Agent/build/aarch64le/qmora-rt root@localhost:
ssh -p 2222 root@localhost ./qmora-rt -p 63
```

Every step qMora automates, with the commands, is in the tutorial:
[`Tutorial/qnx-8-on-apple-silicon.md`](Tutorial/qnx-8-on-apple-silicon.md).

## Repository

| Folder | Contents |
|---|---|
| `App/` | The macOS app (SwiftUI) |
| `Agent/` | C programs that run on the QNX 8.0 target |
| `Templates/` | Project templates (C, QNX 8.0) |
| `Gallery/` | Catalog of official QNX samples (metadata only; code is downloaded from QNX's repositories) |
| `MCP/` | `qmora-mcp`, the MCP server for AI assistants |
| `Skill/` | The `qnx-qmora` skill for AI assistants |
| `Patches/` | QEMU patch and build script for hardware acceleration |
| `Phone/` | Companion iPhone app (read-only status of a target) |
| `Tutorial/` | Step-by-step tutorial |

## License

[MIT](LICENSE)
