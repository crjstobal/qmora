import SwiftUI

/// Browse QNX's official samples and import them as projects.
struct GallerySheet: View {
    @Environment(ProjectsModel.self) private var model
    @Environment(TargetsModel.self) private var targets
    let onClose: () -> Void

    @State private var category: String?
    @State private var search = ""
    @State private var onlyRunsHere = false

    private var samples: [Sample] { model.catalog?.samples ?? [] }

    private var filtered: [Sample] {
        samples.filter { sample in
            (category == nil || sample.category == category)
                && (!onlyRunsHere || sample.status == .runs)
                && (search.isEmpty || [sample.title, sample.summary, sample.category, sample.source.repo]
                        .contains { $0.localizedCaseInsensitiveContains(search) })
        }
        .sorted { order($0) < order($1) }
    }

    /// What runs here first, then what builds, then guides; catalog order within each.
    private func order(_ sample: Sample) -> Int {
        let status = [Sample.Status.runs: 0, .builds: 1, .guide: 2][sample.status] ?? 3
        return status * 1000 + (samples.firstIndex(of: sample) ?? 0)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HStack(spacing: 0) {
                categoryList.frame(width: 240)
                Divider()
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 14)], spacing: 14) {
                        ForEach(filtered) { sample in
                            SampleCard(sample: sample)
                        }
                    }
                    .padding(16)
                    if filtered.isEmpty {
                        ContentUnavailableView.search(text: search)
                    }
                }
                .scrollIndicators(.never)
            }
            Divider()
            footer
        }
        .frame(width: 1040, height: 720)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text("QNX Samples").font(.title2.bold())
                    HelpButton(.samples)
                }
                Text("Official sample apps from QNX on GitLab and GitHub. Importing downloads them from there into ~/Developer/qMora with a recipe to build and run them.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            TextField("Search", text: $search)
                .textFieldStyle(.roundedBorder)
                .frame(width: 220)
        }
        .padding(20)
    }

    private var categoryList: some View {
        List(selection: Binding(get: { category ?? "" }, set: { category = $0 == "" ? nil : $0 })) {
            Label("All Samples", systemImage: "square.grid.2x2")
                .badge(samples.count)
                .tag("")
            Section("Categories") {
                ForEach(SampleCatalog.categoryOrder, id: \.self) { name in
                    Label(name, systemImage: symbol(for: name))
                        .badge(samples.filter { $0.category == name }.count)
                        .tag(name)
                }
            }
            Section("Show") {
                Toggle("Only what runs here", isOn: $onlyRunsHere)
                    .toggleStyle(.checkbox)
                    .help("Samples qMora builds and runs on the emulated target with one click")
            }
        }
        .listStyle(.sidebar)
    }

    private func symbol(for category: String) -> String {
        switch category {
        case "Start here": "flag"
        case "System & IPC": "arrow.left.arrow.right"
        case "AI & Cloud": "sparkles"
        case "Graphics & Display": "display"
        case "Camera & Vision": "camera"
        case "Drivers": "memorychip"
        case "Robotics & ROS 2": "gearshape.2"
        case "Raspberry Pi Hardware": "cpu"
        default: "wrench.and.screwdriver"
        }
    }

    private var footer: some View {
        HStack(spacing: 14) {
            ForEach([Sample.Status.runs, .builds, .guide], id: \.self) { status in
                Label(status.title, systemImage: status.symbol)
                    .font(.caption)
                    .foregroundStyle(SampleCard.color(status))
            }
            if let updated = model.catalog?.updated {
                Text("Catalog checked \(updated)").font(.caption).foregroundStyle(.tertiary)
            }
            Spacer()
            Button("Done", action: onClose).keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }
}

private struct SampleCard: View {
    @Environment(ProjectsModel.self) private var model
    @Environment(TargetsModel.self) private var targets
    let sample: Sample

    static func color(_ status: Sample.Status) -> Color {
        switch status {
        case .runs: .green
        case .builds: .blue
        case .guide: .secondary
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(sample.title).font(.headline)
                Spacer()
                Label(sample.status.title, systemImage: sample.status.symbol)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Self.color(sample.status))
            }
            Text(sample.summary)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(4)
                .fixedSize(horizontal: false, vertical: true)
            if let note = sample.note {
                Text(note).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            needs
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                Text(([sample.hostName] + sample.languages).joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                Spacer()
                Button {
                    NSWorkspace.shared.open(sample.pageURL)
                } label: {
                    Image(systemName: "arrow.up.right.square")
                }
                .buttonStyle(.borderless)
                .help("Open \(sample.source.repo) on \(sample.hostName)")
                action
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 200, alignment: .topLeading)
        .background(.background.secondary, in: .rect(cornerRadius: 12))
    }

    @ViewBuilder private var needs: some View {
        if sample.needs.isEmpty && sample.status == .runs {
            Label("Runs on qMora's emulated target", systemImage: "checkmark.circle")
                .font(.caption)
                .foregroundStyle(.green)
        } else if !sample.needs.isEmpty {
            FlowLayout(spacing: 4) {
                ForEach(sample.needs, id: \.self) { need in
                    Label(need.title, systemImage: need.symbol)
                        .font(.caption2)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.12), in: .capsule)
                }
            }
        }
    }

    @ViewBuilder private var action: some View {
        if let step = model.importing[sample.id] {
            ProgressView().controlSize(.small)
            Text(step).font(.caption).foregroundStyle(.secondary)
        } else if let project = model.project(forSample: sample) {
            Button("Show") { model.selection = project.id }
        } else {
            Button("Import") {
                model.importSample(sample, targetID: targets.selection ?? targets.targets.first?.id)
            }
            .buttonStyle(.borderedProminent)
        }
    }
}

/// Lays out small views in rows, wrapping as needed.
struct FlowLayout: Layout {
    var spacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width { x = 0; y += rowHeight + spacing; rowHeight = 0 }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x)
        }
        return CGSize(width: min(widest, width), height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX { x = bounds.minX; y += rowHeight + spacing; rowHeight = 0 }
            subview.place(at: CGPoint(x: x, y: y), proposal: .unspecified)
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
