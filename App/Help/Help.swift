import SwiftUI

/// Short explanations behind the (?) buttons, written for people new to QNX.
/// Kept in one place so the wording stays consistent across the app.
enum HelpTopic: String, Identifiable {
    case setup, targets, targetSize, emulation, realDevices, vitals, console, sshPort, testProgram
    case projects, templates, build, run, openIn
    case realtime, responseLatency, controlPriority, cpuLoad, threadTable, emulationTiming, experiment
    case code, qnxAPIs, samples
    case aiAssistants, mcp, docsIndex, skill
    case resilience, crash, ham, microkernel
    case iPhone
    case kernelTrace, traceTimeline

    var id: String { rawValue }

    var title: String {
        switch self {
        case .setup: "What gets installed"
        case .targets: "What is a target?"
        case .targetSize: "CPUs and memory"
        case .emulation: "Emulation and speed"
        case .realDevices: "Real boards"
        case .vitals: "Processes, threads and memory"
        case .console: "The console"
        case .sshPort: "The SSH port"
        case .testProgram: "Run Test Program"
        case .projects: "What is a project?"
        case .templates: "Templates"
        case .build: "Building for QNX"
        case .run: "Running on a target"
        case .openIn: "Editing the code"
        case .realtime: "What is real-time?"
        case .responseLatency: "Response latency"
        case .controlPriority: "The control loop's priority"
        case .cpuLoad: "Simulated AI load"
        case .threadTable: "Threads and priorities"
        case .emulationTiming: "Numbers inside QEMU"
        case .experiment: "The guided experiment"
        case .code: "Reading and editing code"
        case .qnxAPIs: "QNX calls in this file"
        case .samples: "QNX's official samples"
        case .aiAssistants: "AI assistants and QNX"
        case .mcp: "The MCP server"
        case .docsIndex: "The documentation index"
        case .skill: "The skill"
        case .resilience: "Resilience"
        case .crash: "Crashing the driver"
        case .ham: "The High Availability Manager"
        case .microkernel: "Why the rest keeps running"
        case .iPhone: "qMora for iPhone"
        case .kernelTrace: "Kernel tracing"
        case .traceTimeline: "Reading the timeline"
        }
    }

    var text: String {
        switch self {
        case .setup:
            """
            QNX is not a macOS program: its build tools run on Linux or Windows. qMora installs \
            them inside a small Linux container (Apple's `container` tool), so you never deal \
            with Linux yourself.

            • **QEMU** emulates the computer QNX runs on.
            • **QNX SDP 8.0** is the kit to build QNX programs: compiler (`qcc`), headers, libraries.
            • **License**: QNX Everywhere is free for non-commercial use.
            • **Target image**: a ready-to-boot QNX 8.0 system.
            • **Hardware acceleration** (optional): a QEMU built here with qMora's patch, so QNX \
            runs on the Mac's processor instead of being emulated. Everything works without it.
            """
        case .targets:
            """
            In embedded development there are two computers:

            • The **host**, where you write and build code. Your Mac.
            • The **target**, where the program runs. In real life, a car's dashboard, a robot \
            controller or a Raspberry Pi.

            Here each target is a QNX 8.0 machine that qMora emulates with QEMU. Each has its own \
            disk, so you can keep several (one per experiment, or with different CPU counts) and \
            run them at the same time.
            """
        case .targetSize:
            """
            How many processor cores and how much memory the emulated machine gets. Presets are \
            shortcuts; you can set any value.

            A single core behaves like a small microcontroller. Four cores let you see threads \
            running truly in parallel and play with CPU affinity. Memory comes from your Mac \
            while the target runs. You can change both later in Settings, without rebuilding.
            """
        case .emulation:
            """
            Targets are ARM 64-bit machines run by QEMU, in one of two ways:

            • **Hardware-accelerated**: the target's code runs directly on your Mac's processor \
            (Apple's Hypervisor.framework). Programs run at near native speed and timers are \
            accurate. This needs a QEMU with qMora's patch for QNX: build it once in Home, \
            step **Hardware acceleration**; qMora uses it from then on.
            • **Emulated**: QEMU translates every instruction. QNX boots in seconds and programs \
            run fine, but timings are slower and noisier than on real hardware. This is what \
            you get with the stock QEMU from Homebrew.

            The line under the target's name says which one is in use.
            """
        case .realDevices:
            """
            Today qMora creates emulated targets. A real board running QNX, such as a Raspberry \
            Pi 4 or 5 with the QNX Quick Start image, works the same way over the network: \
            qMora connects with SSH, copies programs and runs them. Only Start and Stop are \
            different, because you power the board yourself.
            """
        case .resilience:
            """
            QNX is built so that one failing part does not take the machine down. This demo \
            shows it with a real QNX driver:

            • **qmora-sensor** is a driver: a resource manager serving `/dev/qmora-sensor`.
            • **qmora-reader** is an application reading it 50 times a second.
            • **ham**, QNX's High Availability Manager, watches the driver.

            Crash the driver and watch three things: the application notices for a moment, the \
            driver comes back as a new process, and nothing else on the system restarts.
            """
        case .crash:
            """
            **Crash the Driver** sends the driver `SIGSEGV`, the signal a program gets when it \
            touches memory it should not: the most common way real drivers crash.

            On QNX that kills one process. The application's reads fail (the path disappears) \
            until the driver is back. The chart shows reads per quarter of a second: green \
            worked, red failed.
            """
        case .ham:
            """
            **ham** is QNX's High Availability Manager, part of the QNX SDP. You give it rules \
            made of an *entity* (a process), a *condition* (it died) and *actions* (restart it, \
            run a command, wait for a path to come back). `qmora-guard` sets one such rule with \
            the `libham` API: `ham_attach`, `ham_condition(CONDDEATH)`, `ham_action_restart`.

            ham is itself watched by a Guardian process, so the watcher is watched too. Turn it \
            off to see the difference: the driver stays dead until someone starts it by hand.
            """
        case .microkernel:
            """
            QNX's kernel (procnto) only does scheduling, message passing and memory protection. \
            The disk driver, the network stack, pipes, the log and SSH are separate processes \
            that talk through messages, each in its own protected memory.

            That is why a crashing driver cannot corrupt them: they keep the same process ID \
            (shown here, live from `pidin`), so they never restarted. Only the crashed driver \
            gets a new one.
            """
        case .aiAssistants:
            """
            AI coding assistants know Linux far better than QNX, and they cannot reach your QNX \
            targets. qMora gives them three things:

            • **Tools** through MCP, the standard way assistants call outside programs: start a \
            target, build, run, inspect threads, measure latency.
            • **Knowledge**: a search over QNX's own documentation, so they look things up instead \
            of guessing from Linux habits.
            • **Guidance**: a skill, a short manual on how QNX differs and how to work with qMora.

            They work with any assistant that supports MCP. Your code stays on your Mac.
            """
        case .mcp:
            """
            **MCP** (Model Context Protocol) is an open standard for giving AI assistants tools. \
            qMora includes an MCP server, `qmora-mcp`, inside the app. The assistant starts it and \
            talks to it over standard input and output; nothing listens on the network.

            It works on the same targets and projects you see in qMora. Starting a target goes \
            through the app, which shows its console. Connecting only edits the assistant's \
            settings file, with a backup next to it.
            """
        case .docsIndex:
            """
            The QNX SDP comes with QNX's full documentation (about 5,000 pages). qMora indexes \
            your copy on this Mac, so nothing is downloaded or shared and it matches your SDP version.

            Each page is split into passages, stored two ways:

            • **Keywords** (SQLite full-text search): finds exact names like `MsgSend` or `pidin`.
            • **Meaning** (vectors from Apple's on-device language model): finds passages that \
            answer a question even when they use other words.

            A search runs both and merges the results. The assistant uses it through \
            `search_qnx_docs`; you can try it here.
            """
        case .skill:
            """
            A **skill** is a folder with a `SKILL.md` file that coding agents read when a task \
            matches its description. qMora's skill, `qnx-qmora`, teaches the assistant the work \
            loop (status, docs, build, run, inspect) and the QNX facts that trip up Linux habits: \
            no epoll or eventfd, message passing, priorities, `slay`'s exit status and more.

            QNX publishes its own skills for porting Linux packages; they complement this one.
            """
        case .samples:
            """
            Sample apps published by QNX on gitlab.com/qnx and github.com/qnx. qMora keeps a list \
            of them with a recipe for each; importing downloads the sample from its official \
            repository, so you always get the latest version.

            • **Runs here**: qMora builds it and runs it on your emulated target with one click.
            • **Builds here**: it compiles on your Mac; running it needs the hardware or \
            service it was made for (a Raspberry Pi, a camera, an API key...).
            • **Follow the guide**: imported as is; its README explains what it needs. Many \
            are for the Raspberry Pi, a camera or a display.

            Each sample keeps its own license: check its repository.
            """
        case .code:
            """
            The editor colours C, C++, shell scripts and Makefiles, folds blocks and finds with \
            ⌘F. Calls specific to QNX are **in bold teal** and explained on the right.

            In C and C++ files, **clangd** reads your code against the QNX 8.0 headers as you type:
            • **Completions** appear while you type (or press Esc or ⌃Space).
            • **⌘-click** a name, or ⌃⌘J, to go to its definition, even inside QNX's own headers \
            (they open read-only).
            • **Errors and warnings** are underlined and listed under the code.

            **Debugging:** click a line number to set a breakpoint (click again to remove it), \
            then **Debug** (⌥⌘R). qMora rebuilds without optimisation, starts QNX's debug agent \
            (`pdebug`) on the target and QNX's GDB in its Linux container, joined by an SSH \
            tunnel. At a breakpoint: Continue (⌃⌘Y), Step Over (F6), Step Into (F7), Step Out \
            (F8), the call stack and the variables below. Pause stops the program where it is, \
            even inside a blocking call such as MsgReceive, without cutting it short.

            **Save** with ⌘S. **Build** (⌘B) and **Run** (⌘R) save first. **Open in** hands the \
            folder to any editor you have installed.
            """
        case .qnxAPIs:
            """
            Most of a QNX program is ordinary C and POSIX, exactly as on Linux. This panel lists \
            only what is **different on QNX**, found in the open file:

            • **Message passing**: processes talk by sending messages through the kernel, the \
            heart of QNX's microkernel design.
            • **Resource managers**: ordinary processes that serve a path like `/dev/...`. \
            Drivers and file systems are built this way.
            • **Threads and priorities**: how the real-time scheduler decides who runs.

            Click an entry to jump to where it is used.
            """
        case .realtime:
            """
            A real-time system is not about being fast: it is about being **on time, every time**. \
            A brake controller that usually answers in 10 µs but sometimes takes 50 ms is broken.

            QNX guarantees it with **fixed priorities**: the highest-priority thread that is ready \
            always runs, right away, preempting anything below it. Nothing lower can delay it, \
            however busy the machine is.

            This screen proves it on your target. A small program, **qmora-rt**, runs a control \
            loop that must react to a sensor every millisecond. You add load, change the loop's \
            priority, and watch how quickly it reacts.
            """
        case .responseLatency:
            """
            The time from an event to the moment the thread that handles it starts running.

            In **qmora-rt**, a *sensor* thread (priority 200) stands in for a hardware interrupt: \
            every millisecond it stamps the time with `ClockCycles()` and sends the *control loop* \
            a **pulse**, QNX's small non-blocking message. The control loop stamps the time again \
            when it receives it. The difference is the response latency.

            • **Average** is what you get most of the time.
            • **99% within** is the bound that 99 of every 100 responses stay under: the usual way \
            to judge a real-time system, because one rare hiccup does not move it.
            • **Worst** is what matters for safety: the deadline must hold every time. On a \
            target inside QEMU it also catches the odd pause of QEMU itself.
            • A response later than **1 ms** misses its deadline: the next reading is already due.
            """
        case .controlPriority:
            """
            QNX priorities go from 1 (lowest) to 255. Programs you start get **10** by default; \
            the simulated load runs at **9**.

            • **63, above the load**: whenever the sensor fires, QNX stops a busy thread and runs \
            the control loop at once. Latency stays low and steady under any load.
            • **9, same as the load**: the control loop must wait its turn behind the busy \
            threads (each gets a 4 ms time slice), so it misses deadlines.
            • **8, below the load**: it only runs when nothing above it wants the CPU. With the \
            load on, it practically never runs.

            Changing it restarts qmora-rt with `-p <priority>`; the loop uses SCHED_FIFO.
            """
        case .cpuLoad:
            """
            Starts **qmora-load**: one busy thread per CPU at priority 9, round-robin. It stands \
            in for heavy, unpredictable work, such as an AI model running inference, a video \
            encoder or a bug stuck in a loop.

            It runs just below ordinary programs (10), so the shell and SSH keep working while it \
            saturates every CPU. Put it at 10 and logging in would have to queue behind it too.

            Modern machines mix both worlds: an AI that *proposes* (slow, non-deterministic) and a \
            controller that *decides* (fast, deterministic). On QNX they can share a machine safely \
            because priorities, not luck, decide who runs.
            """
        case .threadTable:
            """
            Every thread on the target, read with QNX's `pidin` once a second.

            • **Priority** is followed by the scheduling policy: **f** FIFO (runs until it \
            blocks or something higher arrives), **r** round-robin (shares the CPU with equals \
            in time slices).
            • **State**: READY wants the CPU, RUNNING has it, RECEIVE waits for a message or \
            pulse, NANOSLEEP sleeps.

            Watch **control-loop**: it waits in RECEIVE until the sensor's pulse arrives. Its \
            priority is the one you choose above.
            """
        case .emulationTiming:
            """
            Your target runs inside QEMU on this Mac, so the numbers are not those of a board.

            • **Hardware-accelerated** (qMora's patched QEMU): QNX's code runs on the Mac's \
            processor and responds in a few microseconds, close to real hardware. The worst \
            case still includes moments when macOS itself pauses the virtual CPU.
            • **Emulated** (stock QEMU): every instruction is translated. Absolute numbers are \
            higher and noisier, and timers run late.

            Either way, what carries over to real hardware is the **comparison**: the same \
            program, the same load, only the priority changes.
            """
        case .experiment:
            """
            Runs four settings for 8 seconds each and keeps the results in the table:

            1. Idle machine, control loop at 63.
            2. Load on every CPU, control loop at 63.
            3. Load on, control loop at 9 (same as the load).
            4. Load on, control loop back at 63.

            You can also change the settings by hand at any time.
            """
        case .vitals:
            """
            Read live from QNX with `pidin info` every 3 seconds.

            • A **process** is a running program with its own memory. On QNX even drivers and \
            file systems are processes.
            • A **thread** is a sequence of work inside a process. QNX schedules threads, not \
            processes: each thread has its own priority from 1 to 255, and the highest-priority \
            ready thread always runs first.
            • **Memory used** is what QNX has handed out, out of what the target was given.
            """
        case .console:
            """
            The target's serial console: what QNX prints while it boots, plus qMora's own steps \
            (in blue) and the output of your programs (in green). It is read-only; use Open \
            Terminal to type commands.
            """
        case .kernelTrace:
            """
            QNX's kernel can log what it does: every time it picks a thread to run, every state \
            change, every message, pulse and interrupt, with a timestamp from the CPU's cycle \
            counter. That is what QNX's System Profiler shows.

            qMora copies `tracelogger` and `traceprinter` from the SDP to the target, records for \
            the time you pick (`tracelogger -w`, wide mode, with priorities), converts the log to \
            text on the target and brings it to the Mac. Each trace is kept in ~/.qmora/traces \
            with its `.kev` file, which QNX's own tools can open.
            """
        case .traceTimeline:
            """
            • **CPU rows** show which thread ran on each CPU, coloured by process. Gaps are idle. \
            Yellow ticks are interrupts.
            • **Thread rows**, highest priority first: a full bar while the thread runs, a pale \
            bar while it is ready but waiting for a CPU, a thin line while it is blocked \
            (waiting for a message, a reply, a mutex, a timer…).
            • **Arrows** are messages (orange) and pulses (purple) from the sender to the \
            thread that received them: QNX's message passing, live.

            A thread that is ready for long while a lower-priority one runs would be a bug in a \
            real-time system. On QNX you should not find one.
            """
        case .iPhone:
            """
            qMora starts a small read-only status server on the target (`qmora-status`, port \
            8790 inside QNX) and announces it on your Wi-Fi. qMora for iPhone finds it on its \
            own and shows the target live: CPU load, every thread with its priority, and the \
            Real-time and Resilience demos while they run. On a real board (a Raspberry Pi in a \
            robot), copy `qmora-status` to it, start it, and type its address in the phone: the \
            phone talks to QNX directly, no Mac needed. The server only reads, and runs at \
            priority 10, below any control loop.
            """
        case .sshPort:
            """
            Each target runs an SSH server. qMora forwards it to a port on your Mac (2222 for \
            the first target, then 2223...), and logs in as root with its own key, so you never \
            type a password. From any terminal: `ssh -p 2222 -i ~/.qmora/ssh/id_ed25519 root@localhost`.
            """
        case .testProgram:
            """
            Proves the whole chain works: qMora compiles a small C program with `qcc` on your \
            Mac, copies it to this target and runs it. It prints what only QNX knows: the CPUs \
            in the system page, its thread priority and the clock tick.
            """
        case .projects:
            """
            A project is a folder with C source files and a Makefile, in ~/Developer/qMora. \
            qMora builds it for QNX on your Mac and runs it on the target you pick.

            • **Left:** your projects. Unfold one to see its files; click a file to edit it.
            • **Centre:** the project's README, or the file you opened.
            • **Right:** the QNX calls in that file, explained.
            • **Below:** the output of the last build and run.

            The folder is yours: edit it with any editor, put it in git, build it from the \
            command line.
            """
        case .templates:
            """
            Each template is a small working program that shows one idea that makes QNX \
            different, with a README that explains it:

            • **Hello QNX**: cross-compiling and the system page.
            • **Message Passing**: how QNX processes talk, and priority inheritance.
            • **Resource Manager**: your own device in /dev, served by a normal process.
            """
        case .build:
            """
            Building runs `make` with `qcc -Vgcc_ntoaarch64le`: the QNX compiler, targeting \
            64-bit ARM. It runs inside qMora's Linux container because QNX has no macOS tools. \
            The programs land in build/aarch64le inside the project folder.
            """
        case .run:
            """
            qMora copies the built programs and run.sh to the target (into ~/qmora/<project>) \
            over SSH, then runs run.sh there. Edit run.sh to change what happens, for example \
            to start a server before its client. If the target is off, qMora starts it first.
            """
        case .openIn:
            """
            qMora does not try to replace your editor. Open the project in the one you like; \
            qMora picks up your changes the next time you build.
            """
        }
    }
}

/// A small (?) button that shows a topic in a popover.
struct HelpButton: View {
    let topic: HelpTopic
    @State private var isShowing = false

    init(_ topic: HelpTopic) { self.topic = topic }

    var body: some View {
        Button {
            isShowing.toggle()
        } label: {
            Image(systemName: "questionmark.circle")
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .help(topic.title)
        .popover(isPresented: $isShowing, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                Text(topic.title).font(.headline)
                Text(LocalizedStringKey(topic.text))
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            .frame(width: 340, alignment: .leading)
        }
    }
}

/// A large page title with a (?) next to it, used at the top of each section.
struct SectionTitle: View {
    let title: String
    let topic: HelpTopic
    var subtitle: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title).font(.largeTitle.bold())
                HelpButton(topic).font(.title3)
            }
            if let subtitle {
                Text(subtitle).font(.title3).foregroundStyle(.secondary)
            }
        }
    }
}
