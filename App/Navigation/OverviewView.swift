import SwiftUI

/// The first page: what is on this Mac (targets, projects, the docs) and where to go next.
struct OverviewView: View {
    @Environment(Navigation.self) private var nav
    @Environment(TargetsModel.self) private var targets
    @Environment(ProjectsModel.self) private var projects
    @Environment(AIModel.self) private var ai
    @State private var question = ""

    private let tint = Page.overview.tint

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 34) {
                greeting
                if !targets.sdkInstalled { setupCard }
                targetsSection
                projectsSection
                labSection
                docsSection
            }
            .pageLayout(maxWidth: 1120)
        }
        .scrollIndicators(.never)
        .edgeFade(top: false)
        .backdrop(tint)
        .navigationTitle("Overview")
        .task { ai.refresh() }
    }

    // MARK: Greeting

    private var greeting: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(Date.now.formatted(.dateTime.weekday(.wide).month(.wide).day()).uppercased())
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(greetingText)
                .font(.system(size: 34, weight: .bold, design: .rounded))
                .foregroundStyle(LinearGradient(colors: [tint.shifted(bright: 0.15), Palette.violet.color],
                                                startPoint: .leading, endPoint: .trailing))
            Text("QNX 8.0 on this Mac: build, run and debug on emulated targets, and watch real-time behaviour as it happens.")
                .font(.title3)
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                let running = targets.targets.filter { targets.runtime($0).state.isRunning }.count
                StatPill(symbol: "cpu", value: "\(running)/\(targets.targets.count)", label: "targets running",
                         tint: running > 0 ? .green : .secondary)
                StatPill(symbol: "hammer", value: "\(projects.projects.count)", label: "projects", tint: Palette.projects.color)
                if case .ready(let line) = ai.docs, let pages = line.split(separator: " ").first {
                    StatPill(symbol: "book", value: String(pages), label: "doc pages indexed", tint: Page.docs.tint.color)
                }
                StatPill(symbol: Paths.usesHardwareAcceleration ? "bolt.fill" : "tortoise",
                         value: Paths.usesHardwareAcceleration ? "Hardware" : "Emulated",
                         label: "acceleration", tint: Paths.usesHardwareAcceleration ? .yellow : .secondary)
            }
            .padding(.top, 4)
        }
    }

    private var greetingText: String {
        let hour = Calendar.current.component(.hour, from: .now)
        let part = hour < 5 ? "Good evening" : hour < 12 ? "Good morning" : hour < 20 ? "Good afternoon" : "Good evening"
        let first = NSFullUserName().split(separator: " ").first.map(String.init) ?? ""
        return first.isEmpty ? part : "\(part), \(first)"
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
        VStack(alignment: .leading, spacing: 12) {
            SectionHeading(title: "Ask the QNX docs", symbol: "book", help: .docsIndex)
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("How do I restart a crashed driver?", text: $question)
                    .textFieldStyle(.plain)
                    .onSubmit { if !question.isEmpty { nav.searchDocs(question) } }
                Button("Search") { nav.searchDocs(question) }
                    .disabled(question.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .font(.title3)
            .card(padding: 14)
        }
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
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

private struct LabCard: View {
    @Environment(Navigation.self) private var nav
    let page: Page
    let question: String
    let text: String

    var body: some View {
        Button { nav.go(page) } label: {
            VStack(alignment: .leading, spacing: 10) {
                IconTile(symbol: page.symbol, tint: page.tint, size: 40)
                Text(page.title.uppercased())
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(page.tint.color)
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
                    LinearGradient(colors: [page.tint.color.opacity(0.16), .clear], startPoint: .top, endPoint: .bottom)
                }
                .clipShape(.rect(cornerRadius: 14))
            }
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.primary.opacity(0.07)))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}
