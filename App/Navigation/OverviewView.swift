import SwiftUI

/// The first page: what is on this Mac (targets, projects, the docs) and where to go next.
struct OverviewView: View {
    @Environment(Navigation.self) private var nav
    @Environment(TargetsModel.self) private var targets
    @Environment(ProjectsModel.self) private var projects
    @Environment(AIModel.self) private var ai
    @State private var question = ""
    @FocusState private var asking: Bool
    @Environment(\.qmoraTheme) private var qmora

    private let tint = Page.overview.tint

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                docsSection
                if !targets.sdkInstalled { setupCard }
                targetsSection
                projectsSection
                labSection
            }
            .pageLayout(maxWidth: 1120)
        }
        .scrollIndicators(.never)
        .edgeFade(top: false)
        .backdrop(tint)
        .navigationTitle("Overview")
        .task { ai.refresh() }
    }

    // MARK: Status

    /// One line: what is running, how much there is, and how targets run.
    private var stats: some View {
        HStack(spacing: 8) {
            let running = targets.targets.filter { targets.runtime($0).state.isRunning }.count
            StatPill(symbol: "cpu", value: "\(running)/\(targets.targets.count)", label: "targets running",
                     tint: running > 0 ? .green : .secondary)
            StatPill(symbol: "hammer", value: "\(projects.projects.count)", label: "projects")
            if case .ready(let line) = ai.docs, let pages = line.split(separator: " ").first {
                StatPill(symbol: "book", value: String(pages), label: "doc pages indexed")
            }
            StatPill(symbol: Paths.usesHardwareAcceleration ? "bolt" : "tortoise",
                     value: Paths.usesHardwareAcceleration ? "Hardware" : "Emulated", label: "acceleration")
        }
    }

    private var setupCard: some View {
        HStack(spacing: 16) {
            IconTile(symbol: "arrow.down.circle", tint: Palette.blue, size: 46)
            VStack(alignment: .leading, spacing: 3) {
                Text("Set up QNX on this Mac").font(.headline)
                Text("QEMU, the Linux container for QNX's tools, the QNX SDK and your first target, in order, in one click.")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Open Setup") { nav.go(.setup) }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
        }
        .card(padding: 18)
    }

    // MARK: Targets

    private var targetsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeading(title: "Targets", symbol: "cpu", count: targets.targets.count, help: .targets) {
                Button("New Target", systemImage: "plus") { nav.sheet = .newTarget }
                    .buttonStyle(.borderless)
                    .disabled(!targets.sdkInstalled)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 12)], spacing: 12) {
                ForEach(targets.targets) { target in
                    TargetCard(target: target, runtime: targets.runtime(target))
                }
                if targets.sdkInstalled {
                    AddCard(title: "New Target", subtitle: "An emulated QNX 8.0 machine") { nav.sheet = .newTarget }
                }
            }
        }
    }

    // MARK: Projects

    private var projectsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeading(title: "Projects", symbol: "hammer", count: projects.projects.count, help: .projects) {
                HStack(spacing: 14) {
                    Button("QNX Samples", systemImage: "square.grid.2x2") { nav.sheet = .samples }
                    Button("New Project", systemImage: "plus") { nav.sheet = .newProject }
                }
                .buttonStyle(.borderless)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 12)], spacing: 12) {
                ForEach(projects.projects) { project in
                    ProjectCard(project: project)
                }
                AddCard(title: "New Project", subtitle: "From a template or a QNX sample") { nav.sheet = .newProject }
            }
        }
    }

    // MARK: Lab

    private var labSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeading(title: "Lab", symbol: "flask")
            Text("Three experiments that show what makes QNX different, running on your target.")
                .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                LabCard(page: .realtime, question: "Does the control loop react on time?",
                        text: "A sensor fires every millisecond. Load every CPU, change the loop's priority, and watch its response time.")
                LabCard(page: .resilience, question: "What if a driver crashes?",
                        text: "Kill a driver on purpose. On a microkernel the rest keeps running, and the driver comes back.")
                LabCard(page: .trace, question: "What did the kernel actually do?",
                        text: "Record every thread switch, message and interrupt, and read them on a timeline, microsecond by microsecond.")
            }
        }
    }

    // MARK: Docs

    private var docsSection: some View {
        let accent = qmora ? Palette.brand.color : Color.qAccent
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "sparkle.magnifyingglass").foregroundStyle(accent)
                TextField("Ask the QNX docs: how do I restart a crashed driver? MsgSend? pidin?", text: $question)
                    .textFieldStyle(.plain)
                    .focused($asking)
                    .onSubmit { if !question.isEmpty { nav.searchDocs(question) } }
                Button("Ask") { nav.searchDocs(question) }
                    .buttonStyle(.borderedProminent)
                    .disabled(question.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .font(.title3)
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .background(qmora ? Color.white : Color.cardSurface, in: .rect(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(accent.opacity(asking ? 0.7 : 0.35), lineWidth: asking ? 1.5 : 1))
            .shadow(color: accent.opacity(asking ? 0.28 : 0.16), radius: asking ? 14 : 10)
            .animation(.easeOut(duration: 0.15), value: asking)
            // Anywhere on the box: the text cursor, and a click puts it in the field.
            .contentShape(.rect)
            .pointerStyle(.horizontalText)
            .onTapGesture { asking = true }
            aiHint
            stats
        }
    }

    /// For those who would rather ask their own AI assistant.
    @ViewBuilder private var aiHint: some View {
        let connected = AIClient.all.filter { ai.clients[$0.id]?.connected == true }
        HStack(spacing: 8) {
            Image(systemName: "sparkles").foregroundStyle(.secondary)
            if let first = connected.first {
                Text("\(first.name) is connected to qMora: ask it about QNX, and it can also build, run and measure on your targets.")
                    .foregroundStyle(.secondary)
            } else {
                Text("Prefer your AI assistant? Connect Claude Code, Codex or Cursor to qMora and ask it directly; it can also build and run on your targets.")
                    .foregroundStyle(.secondary)
                Button("Connect an Assistant") { nav.go(.ai) }
                    .buttonStyle(.link)
            }
        }
        .font(.callout)
        .padding(.leading, 4)
    }
}

// MARK: - Cards

private struct TargetCard: View {
    @Environment(Navigation.self) private var nav
    @Environment(TargetsModel.self) private var model
    let target: TargetConfig
    let runtime: TargetRuntime

    var body: some View {
        Button { nav.selection = .target(target.id) } label: {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    IconTile(symbol: "cpu", tint: Palette.targets, size: 36)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(target.name).font(.headline).lineLimit(1)
                        Text(target.summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                HStack(spacing: 6) {
                    StatusDot(state: runtime.state, size: 8)
                    Text(runtime.state.title).font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    if runtime.state.isRunning {
                        Button("Stop") { model.stop(target) }
                    } else {
                        Button("Start", systemImage: "play.fill") { model.start(target) }
                            .disabled(runtime.state.isBusy)
                    }
                }
                .controlSize(.small)
            }
            .card(padding: 14)
            .hoverHighlight()
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

private struct ProjectCard: View {
    @Environment(Navigation.self) private var nav
    @Environment(ProjectsModel.self) private var model
    let project: Project

    var body: some View {
        let template = model.template(for: project)
        Button {
            nav.expandedProjects.insert(project.id)
            nav.selection = .project(project.id)
        } label: {
            HStack(spacing: 12) {
                IconTile(symbol: template?.symbol ?? (project.isSample ? "shippingbox" : "doc.text"),
                         tint: project.isSample ? Palette.amber : Palette.projects, size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(project.name).font(.headline).lineLimit(1)
                    Text(project.isSample ? "QNX sample" : (template?.title ?? project.template))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                if let result = model.runtime(project).lastResult {
                    Image(systemName: result.succeeded ? "checkmark.circle.fill" : "xmark.octagon.fill")
                        .foregroundStyle(result.succeeded ? .green : .red)
                }
            }
            .card(padding: 12)
            .hoverHighlight()
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

private struct LabCard: View {
    @Environment(Navigation.self) private var nav
    @Environment(\.qmoraTheme) private var qmora
    let page: Page
    let question: String
    let text: String

    var body: some View {
        Button { nav.go(page) } label: {
            VStack(alignment: .leading, spacing: 10) {
                IconTile(symbol: page.symbol, tint: page.tint, size: 40)
                Text(page.title.uppercased())
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(qmora ? Palette.brand.color : page.tint.color)
                Text(question).font(.headline)
                Text(text)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(16)
            .background {
                ZStack {
                    Color.clear.background(.cardSurface)
                    LinearGradient(colors: [(qmora ? Palette.brand : page.tint).color.opacity(0.05), .clear], startPoint: .top, endPoint: .bottom)
                }
                .clipShape(.rect(cornerRadius: 14))
            }
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.primary.opacity(0.07)))
            .hoverHighlight()
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// The last card of a grid: makes a new one.
private struct AddCard: View {
    let title: String
    let subtitle: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(.secondary.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    Image(systemName: "plus").font(.system(size: 15, weight: .medium))
                }
                .frame(width: 36, height: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(hovering ? .primary : .secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(12)
            .background(hovering ? Color.primary.opacity(0.04) : .clear, in: .rect(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14)
                .strokeBorder(.primary.opacity(0.14), style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
