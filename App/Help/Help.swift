import SwiftUI

/// Short explanations behind the (?) buttons, written for people new to QNX.
/// Kept in one place so the wording stays consistent across the app.
enum HelpTopic: String, Identifiable {
    case setup, targets, targetSize, emulation, realDevices, vitals, console, sshPort, testProgram
    case projects, templates, build, run, openIn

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
            Targets run as ARM 64-bit machines emulated by QEMU, instruction by instruction. \
            QNX boots in seconds and programs run fine, but timings are slower and noisier than \
            on real hardware.

            Apple Silicon can run ARM virtual machines at native speed (Hypervisor.framework), \
            but QNX's QEMU startup does not support the interrupt controller it offers yet. \
            qMora will switch to it when that is solved.
            """
        case .realDevices:
            """
            Today qMora creates emulated targets. A real board running QNX, such as a Raspberry \
            Pi 4 or 5 with the QNX Quick Start image, works the same way over the network: \
            qMora connects with SSH, copies programs and runs them. Only Start and Stop are \
            different, because you power the board yourself.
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
            qMora builds it for QNX on your Mac and runs it on the target you pick. The folder \
            is yours: edit it with any editor, put it in git, build it from the command line.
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
