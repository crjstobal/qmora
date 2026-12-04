import AppKit
import SwiftUI

/// One row of the timeline: a CPU (what ran on it) or a thread (what state it was in).
struct TimelineRow: Identifiable {
    enum Kind { case cpu(Int), thread(ThreadKey) }
    let id: String
    let kind: Kind
    let title: String
    let subtitle: String
    let color: Color
}

/// A stable colour per process, the same in every trace.
enum TraceColors {
    private static let palette: [Color] = [
        Color(red: 0.36, green: 0.62, blue: 0.98), Color(red: 0.98, green: 0.55, blue: 0.24),
        Color(red: 0.33, green: 0.80, blue: 0.47), Color(red: 0.88, green: 0.36, blue: 0.62),
        Color(red: 0.62, green: 0.46, blue: 0.95), Color(red: 0.25, green: 0.78, blue: 0.80),
        Color(red: 0.95, green: 0.78, blue: 0.25), Color(red: 0.92, green: 0.38, blue: 0.36),
        Color(red: 0.55, green: 0.74, blue: 0.30), Color(red: 0.40, green: 0.48, blue: 0.86),
        Color(red: 0.80, green: 0.55, blue: 0.85), Color(red: 0.62, green: 0.62, blue: 0.66),
    ]

    static func color(for name: String) -> Color {
        if name.hasPrefix("procnto") { return Color(red: 0.62, green: 0.62, blue: 0.66) }
        if name.hasPrefix("qmora-rt") { return Color(red: 0.25, green: 0.78, blue: 0.80) }
        if name.hasPrefix("qmora-load") { return Color(red: 0.98, green: 0.55, blue: 0.24) }
        var hash: UInt32 = 2_166_136_261
        for byte in name.utf8 { hash = (hash ^ UInt32(byte)) &* 16_777_619 }
        return palette[Int(hash % UInt32(palette.count - 1))]
    }
}

/// The kernel trace as a timeline: CPUs on top, then threads by priority, messages as arrows.
/// Pinch or ⌘-scroll to zoom, scroll sideways or drag to move, double-click to zoom in.
struct TraceTimeline: View {
    let trace: TraceData
    let rows: [TimelineRow]
    @Binding var window: ClosedRange<Double>
    @Binding var selection: ThreadKey?

    @State private var hover: CGPoint?
    @State private var dragStart: ClosedRange<Double>?
    @State private var monitor: Any?
    /// The view's frame in the window, for the trackpad monitor; read in body so it redraws.
    @State private var frame: CGRect = .zero

    nonisolated static let labelWidth: CGFloat = 230
    static let axisHeight: CGFloat = 26
    static let cpuRowHeight: CGFloat = 30
    static let threadRowHeight: CGFloat = 20

    var body: some View {
        // Everything the drawing depends on is read here, in body, so SwiftUI redraws when it
        // changes (a Canvas closure reading @State directly is not tracked).
        let geometry = Geometry(window: window, width: frame.width)
        let hovered = hover, selected = selection
        Canvas(rendersAsynchronously: false) { context, size in
            draw(in: &context, size: size, geometry: Geometry(window: geometry.window, width: size.width),
                 hover: hovered, selection: selected)
        }
        .frame(height: Self.axisHeight + rows.reduce(0) { $0 + height(of: $1) } + 8)
        .background(Color(nsColor: .textBackgroundColor))
        .overlay(alignment: .topLeading) { tooltip }
        .onContinuousHover { phase in
            if case .active(let point) = phase { hover = point } else { hover = nil }
        }
        .gesture(DragGesture(minimumDistance: 3)
            .onChanged { drag in
                guard drag.startLocation.x > Self.labelWidth else { return }
                let start = dragStart ?? window
                dragStart = start
                let dt = -Double(drag.translation.width) / timeScale(for: start)
                pan(start, by: dt)
            }
            .onEnded { _ in dragStart = nil })
        .simultaneousGesture(SpatialTapGesture(count: 2).onEnded { tap in
            guard tap.location.x > Self.labelWidth else { return }
            zoom(by: 0.5, around: time(at: tap.location.x))
        })
        .simultaneousGesture(SpatialTapGesture(count: 1).onEnded { tap in
            selection = row(at: tap.location.y).flatMap { row in
                if case .thread(let key) = row.kind { return key } else { return nil }
            }
        })
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
        .onAppear(perform: installMonitor)
        .onDisappear {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }

    // MARK: Geometry

    /// Maps time to x for one drawing: the visible window over the plot's width.
    struct Geometry {
        let window: ClosedRange<Double>
        let width: CGFloat
        var plotWidth: CGFloat { max(width - TraceTimeline.labelWidth, 1) }
        var scale: Double { Double(plotWidth) / max(window.upperBound - window.lowerBound, 1e-9) }
        func x(_ seconds: Double) -> CGFloat { TraceTimeline.labelWidth + CGFloat((seconds - window.lowerBound) * scale) }
        func time(at x: CGFloat) -> Double { window.lowerBound + Double(x - TraceTimeline.labelWidth) / scale }
    }

    private var geometry: Geometry { Geometry(window: window, width: frame.width) }
    private var plotWidth: CGFloat { geometry.plotWidth }
    private func timeScale(for range: ClosedRange<Double>) -> Double { Geometry(window: range, width: frame.width).scale }
    private func time(at x: CGFloat) -> Double { geometry.time(at: x) }

    private func height(of row: TimelineRow) -> CGFloat {
        if case .cpu = row.kind { return Self.cpuRowHeight }
        return Self.threadRowHeight
    }

    private func rowTop(_ index: Int) -> CGFloat {
        Self.axisHeight + rows.prefix(index).reduce(0) { $0 + height(of: $1) }
    }

    private func row(at y: CGFloat) -> TimelineRow? {
        var top = Self.axisHeight
        for row in rows {
            let h = height(of: row)
            if y >= top && y < top + h { return row }
            top += h
        }
        return nil
    }

    // MARK: Zoom and pan

    private func zoom(by factor: Double, around center: Double) {
        let span = window.upperBound - window.lowerBound
        let newSpan = min(max(span * factor, 2e-6), trace.duration)
        let ratio = (center - window.lowerBound) / span
        let lower = center - newSpan * ratio
        setWindow(lower, lower + newSpan)
    }

    private func pan(_ from: ClosedRange<Double>, by dt: Double) {
        setWindow(from.lowerBound + dt, from.upperBound + dt)
    }

    private func setWindow(_ lower: Double, _ upper: Double) {
        let span = upper - lower
        var lower = lower
        lower = min(max(lower, 0), max(trace.duration - span, 0))
        window = lower...(lower + span)
    }

    /// Trackpad: pinch or ⌘-scroll zooms, sideways scroll pans. Only over the timeline.
    private func installMonitor() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .magnify]) { event in
            guard let window = event.window, window.isKeyWindow else { return event }
            let location = event.locationInWindow
            let flipped = CGPoint(x: location.x, y: (window.contentView?.bounds.height ?? 0) - location.y)
            guard frame.contains(flipped), flipped.x > frame.minX + Self.labelWidth else { return event }
            let at = time(at: flipped.x - frame.minX)
            if event.type == .magnify {
                zoom(by: 1 - Double(event.magnification), around: at)
                return nil
            }
            if event.modifierFlags.contains(.command) {
                zoom(by: 1 + Double(event.scrollingDeltaY) * 0.01, around: at)
                return nil
            }
            if abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) {
                pan(self.window, by: -Double(event.scrollingDeltaX) / timeScale(for: self.window))
                return nil
            }
            return event
        }
    }

    // MARK: Drawing

    private func draw(in context: inout GraphicsContext, size: CGSize, geometry g: Geometry, hover: CGPoint?, selection: ThreadKey?) {
        let plot = CGRect(x: Self.labelWidth, y: 0, width: size.width - Self.labelWidth, height: size.height)
        // Rows: labels and backgrounds.
        for (index, row) in rows.enumerated() {
            let top = rowTop(index)
            let h = height(of: row)
            if index % 2 == 1 {
                context.fill(Path(CGRect(x: 0, y: top, width: size.width, height: h)), with: .color(.primary.opacity(0.035)))
            }
            if case .thread(let key) = row.kind, key == selection {
                context.fill(Path(CGRect(x: 0, y: top, width: size.width, height: h)), with: .color(.accentColor.opacity(0.14)))
            }
            drawLabel(row, top: top, height: h, in: &context)
        }
        context.stroke(Path { $0.move(to: CGPoint(x: Self.labelWidth, y: 0)); $0.addLine(to: CGPoint(x: Self.labelWidth, y: size.height)) },
                       with: .color(.secondary.opacity(0.3)))

        var plotContext = context
        plotContext.clip(to: Path(plot))
        drawAxis(in: &plotContext, size: size, g)
        for (index, row) in rows.enumerated() {
            let top = rowTop(index)
            switch row.kind {
            case .cpu(let cpu): drawCPU(cpu, top: top, in: &plotContext, g, selection: selection)
            case .thread(let key): drawThread(key, color: row.color, top: top, in: &plotContext, g)
            }
        }
        drawMessages(in: &plotContext, g, selection: selection)
        if let hover, hover.x > Self.labelWidth {
            plotContext.stroke(Path { $0.move(to: CGPoint(x: hover.x, y: 0)); $0.addLine(to: CGPoint(x: hover.x, y: size.height)) },
                               with: .color(.primary.opacity(0.35)), lineWidth: 1)
        }
    }

    private func drawLabel(_ row: TimelineRow, top: CGFloat, height h: CGFloat, in context: inout GraphicsContext) {
        let isCPU: Bool = { if case .cpu = row.kind { true } else { false } }()
        context.fill(Path(roundedRect: CGRect(x: 10, y: top + h / 2 - 4, width: 8, height: 8), cornerRadius: 2), with: .color(row.color))
        let title = Text(row.title).font(isCPU ? .callout.weight(.semibold) : .caption).foregroundStyle(.primary)
        let subtitle = Text(row.subtitle).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
        context.draw(context.resolve(title), in: CGRect(x: 24, y: top + (h - 15) / 2, width: Self.labelWidth - 74, height: 16))
        context.draw(context.resolve(subtitle), at: CGPoint(x: Self.labelWidth - 8, y: top + h / 2), anchor: .trailing)
    }

    private func drawAxis(in context: inout GraphicsContext, size: CGSize, _ g: Geometry) {
        let window = g.window
        let x = g.x
        let span = window.upperBound - window.lowerBound
        let step = Self.niceStep(span / 8)
        var t = (window.lowerBound / step).rounded(.up) * step
        while t <= window.upperBound {
            let px = x(t)
            context.stroke(Path { $0.move(to: CGPoint(x: px, y: Self.axisHeight - 6)); $0.addLine(to: CGPoint(x: px, y: size.height)) },
                           with: .color(.secondary.opacity(0.12)), lineWidth: 1)
            context.draw(context.resolve(Text(Self.format(t, step: step)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)),
                         at: CGPoint(x: px + 3, y: 9), anchor: .leading)
            t += step
        }
    }

    private func drawCPU(_ cpu: Int, top: CGFloat, in context: inout GraphicsContext, _ g: Geometry, selection: ThreadKey?) {
        let window = g.window
        let x = g.x
        guard cpu < trace.cpuSlices.count else { return }
        let slices = trace.cpuSlices[cpu]
        let inset: CGFloat = 4
        var lastX: CGFloat = -1
        for index in firstIndex(in: slices, endingAfter: window.lowerBound)..<slices.count {
            let slice = slices[index]
            let start = trace.seconds(slice.start)
            if start > window.upperBound { break }
            if trace.isIdle(slice.thread) { continue }
            var x0 = x(start), x1 = x(trace.seconds(slice.end))
            if x1 < lastX + 0.5 { continue }
            x0 = max(x0, lastX)
            x1 = max(x1, x0 + 1)
            lastX = x1
            let color = TraceColors.color(for: trace.processName(slice.thread.pid))
            let isSelected = selection == slice.thread
            context.fill(Path(CGRect(x: x0, y: top + inset, width: x1 - x0, height: Self.cpuRowHeight - inset * 2)),
                         with: .color(isSelected ? .accentColor : color))
        }
        // Interrupts: small ticks above the bar.
        if cpu < trace.interrupts.count {
            let ticks = trace.interrupts[cpu]
            var lastTick: CGFloat = -10
            for index in firstTick(in: ticks, after: window.lowerBound)..<ticks.count {
                let t = trace.seconds(ticks[index])
                if t > window.upperBound { break }
                let px = x(t)
                if px - lastTick < 2 { continue }
                lastTick = px
                context.fill(Path(CGRect(x: px, y: top, width: 1, height: 3)), with: .color(.yellow))
            }
        }
    }

    private func drawThread(_ key: ThreadKey, color: Color, top: CGFloat, in context: inout GraphicsContext, _ g: Geometry) {
        let window = g.window
        let x = g.x
        guard let spans = trace.threads[key]?.spans else { return }
        let mid = top + Self.threadRowHeight / 2
        var lastX: CGFloat = -1
        for index in firstIndex(in: spans, endingAfter: window.lowerBound)..<spans.count {
            let span = spans[index]
            let start = trace.seconds(span.start)
            if start > window.upperBound { break }
            var x0 = x(start), x1 = x(trace.seconds(span.end))
            if x1 < lastX + 0.5 && span.state != .running { continue }
            x0 = max(x0, lastX)
            x1 = max(x1, x0 + 1)
            lastX = x1
            switch span.state {
            case .running:
                context.fill(Path(CGRect(x: x0, y: top + 3, width: x1 - x0, height: Self.threadRowHeight - 6)), with: .color(color))
            case .ready:
                context.fill(Path(CGRect(x: x0, y: top + 5, width: x1 - x0, height: Self.threadRowHeight - 10)), with: .color(color.opacity(0.3)))
            case .dead:
                break
            default:
                context.fill(Path(CGRect(x: x0, y: mid - 1, width: x1 - x0, height: 2)), with: .color(.secondary.opacity(0.35)))
            }
        }
    }

    private func drawMessages(in context: inout GraphicsContext, _ g: Geometry, selection: ThreadKey?) {
        let window = g.window
        let x = g.x
        var rowIndex: [ThreadKey: Int] = [:]
        for (index, row) in rows.enumerated() { if case .thread(let key) = row.kind { rowIndex[key] = index } }
        let lower = window.lowerBound, upper = window.upperBound
        // Arrows only when they can be told apart: fewer than one per 6 points of width.
        // Messages are in receive order: start at the first received in the window (binary
        // search) and stop a second past its end, instead of filtering the whole trace each frame.
        let messages = trace.messages
        var low = 0, high = messages.count
        while low < high {
            let mid = (low + high) / 2
            if trace.seconds(messages[mid].received) < lower { low = mid + 1 } else { high = mid }
        }
        var visible: [TraceMessage] = []
        for message in messages[low...] {
            let received = trace.seconds(message.received)
            if received > upper + 1 { break }
            guard trace.seconds(message.sent) <= upper, rowIndex[message.from] != nil,
                  rowIndex[message.to] != nil, message.from != message.to else { continue }
            visible.append(message)
            if CGFloat(visible.count) * 6 > g.plotWidth { return }
        }
        guard !visible.isEmpty, CGFloat(visible.count) * 6 <= g.plotWidth else { return }
        for message in visible {
            let sent = trace.seconds(message.sent)
            guard let from = rowIndex[message.from], let to = rowIndex[message.to] else { continue }
            let y0 = rowTop(from) + Self.threadRowHeight / 2, y1 = rowTop(to) + Self.threadRowHeight / 2
            let p0 = CGPoint(x: x(sent), y: y0), p1 = CGPoint(x: x(trace.seconds(message.received)), y: y1)
            let color: Color = switch message.kind {
            case .message: .orange
            case .pulse: .purple
            case .reply: .green
            }
            let involved = selection == nil || selection == message.from || selection == message.to
            context.stroke(Path { $0.move(to: p0); $0.addLine(to: p1) }, with: .color(color.opacity(involved ? 0.85 : 0.15)), lineWidth: 1)
            // Arrowhead at the receiver.
            let angle = atan2(p1.y - p0.y, p1.x - p0.x)
            let head = Path { path in
                path.move(to: p1)
                path.addLine(to: CGPoint(x: p1.x - 6 * cos(angle - 0.4), y: p1.y - 6 * sin(angle - 0.4)))
                path.addLine(to: CGPoint(x: p1.x - 6 * cos(angle + 0.4), y: p1.y - 6 * sin(angle + 0.4)))
                path.closeSubpath()
            }
            context.fill(head, with: .color(color.opacity(involved ? 0.85 : 0.15)))
        }
    }

    // MARK: Hover

    @ViewBuilder private var tooltip: some View {
        if let hover, hover.x > Self.labelWidth, let row = row(at: hover.y), let text = describe(row, at: geometry.time(at: hover.x)) {
            Text(text)
                .font(.caption.monospacedDigit())
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(.regularMaterial, in: .rect(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.secondary.opacity(0.3)))
                .fixedSize()
                .offset(x: min(hover.x + 14, max(plotWidth + Self.labelWidth - 300, Self.labelWidth)), y: hover.y + 14)
                .allowsHitTesting(false)
        }
    }

    private func describe(_ row: TimelineRow, at t: Double) -> String? {
        let time = Self.format(t, step: 1e-6)
        switch row.kind {
        case .cpu(let cpu):
            guard cpu < trace.cpuSlices.count else { return nil }
            let slices = trace.cpuSlices[cpu]
            let index = firstIndex(in: slices, endingAfter: t)
            guard index < slices.count, trace.seconds(slices[index].start) <= t else { return "CPU \(cpu) · \(time)" }
            let slice = slices[index]
            if trace.isIdle(slice.thread) { return "CPU \(cpu) · idle · \(time)" }
            return "CPU \(cpu) · \(time)\n\(trace.threadName(slice.thread))\npriority \(slice.priority) · ran \(Self.duration(Double(slice.end - slice.start) / trace.cyclesPerSecond))"
        case .thread(let key):
            guard let spans = trace.threads[key]?.spans else { return nil }
            let index = firstIndex(in: spans, endingAfter: t)
            guard index < spans.count, trace.seconds(spans[index].start) <= t else { return "\(trace.threadName(key)) · \(time)" }
            let span = spans[index]
            let length = Self.duration(Double(span.end - span.start) / trace.cyclesPerSecond)
            let place = span.state == .running ? " on CPU \(span.cpu)" : ""
            return "\(trace.threadName(key)) · \(time)\n\(span.state.title)\(place)\npriority \(span.priority) · for \(length)"
        }
    }

    // MARK: Search

    private func firstIndex(in slices: [CPUSlice], endingAfter seconds: Double) -> Int {
        var low = 0, high = slices.count
        while low < high {
            let mid = (low + high) / 2
            if trace.seconds(slices[mid].end) < seconds { low = mid + 1 } else { high = mid }
        }
        return low
    }

    private func firstIndex(in spans: [StateSpan], endingAfter seconds: Double) -> Int {
        var low = 0, high = spans.count
        while low < high {
            let mid = (low + high) / 2
            if trace.seconds(spans[mid].end) < seconds { low = mid + 1 } else { high = mid }
        }
        return low
    }

    private func firstTick(in ticks: [UInt64], after seconds: Double) -> Int {
        var low = 0, high = ticks.count
        while low < high {
            let mid = (low + high) / 2
            if trace.seconds(ticks[mid]) < seconds { low = mid + 1 } else { high = mid }
        }
        return low
    }

    // MARK: Formatting

    /// A length of time in the unit that reads best: 1.23 s, 12.3 ms, 123 µs, 450 ns.
    static func duration(_ seconds: Double) -> String {
        let value = abs(seconds)
        if value >= 1 { return String(format: "%.2f s", seconds) }
        if value >= 1e-3 { return String(format: value >= 0.1 ? "%.0f ms" : value >= 0.01 ? "%.1f ms" : "%.2f ms", seconds * 1e3) }
        if value >= 1e-6 { return String(format: value >= 1e-4 ? "%.0f µs" : "%.1f µs", seconds * 1e6) }
        return String(format: "%.0f ns", seconds * 1e9)
    }

    static func niceStep(_ raw: Double) -> Double {
        guard raw > 0 else { return 1 }
        let power = pow(10, floor(log10(raw)))
        let fraction = raw / power
        let nice: Double = fraction < 1.5 ? 1 : fraction < 3.5 ? 2 : fraction < 7.5 ? 5 : 10
        return nice * power
    }

    /// An axis label: the unit and decimals follow the tick step, so labels never repeat.
    static func format(_ seconds: Double, step: Double) -> String {
        func decimals(_ scaledStep: Double) -> Int { max(0, Int(ceil(-log10(scaledStep) - 1e-9))) }
        if step >= 0.1 { return String(format: "%.\(decimals(step))f s", seconds) }
        // Past the first millisecond, fine steps still read better in ms: "1000.01 ms", not "1000010 µs".
        if step >= 1e-4 || (abs(seconds) >= 1e-3 && step >= 1e-7) {
            return String(format: "%.\(decimals(step * 1e3))f ms", seconds * 1e3)
        }
        if step >= 1e-7 { return String(format: "%.\(decimals(step * 1e6))f µs", seconds * 1e6) }
        return String(format: "%.0f ns", seconds * 1e9)
    }
}
