import AppKit
@preconcurrency import CodeEditSourceEditor
@preconcurrency import CodeEditTextView

/// Breakpoints in the editor's line-number gutter, as in Xcode: click a line number to add a
/// blue breakpoint arrow, click it again to remove it. The line the program is stopped at gets a
/// green arrow, and a green band across the code.
///
/// CodeEditSourceEditor has no breakpoint support, so this lays a transparent view over its
/// gutter (same coordinates as the text) that takes the clicks and draws the arrows.
@MainActor
final class BreakpointGutter: @preconcurrency TextViewCoordinator {
    var lines: Set<Int> = [] { didSet { overlay?.needsDisplay = true } }
    var executionLine: Int? { didSet { if oldValue != executionLine { showExecutionLine() } } }
    var onToggle: (Int) -> Void = { _ in }

    private weak var controller: TextViewController?
    private var overlay: Overlay?

    func prepareCoordinator(controller: TextViewController) {
        self.controller = controller
        attach(attempt: 0)
    }

    func textViewDidChangeText(controller: TextViewController) {
        overlay?.needsDisplay = true
    }

    /// The gutter exists once the editor has loaded its views: look for it shortly after.
    private func attach(attempt: Int) {
        guard overlay == nil else { return }
        guard let controller, controller.isViewLoaded, let scrollView = controller.scrollView,
              let gutter = Self.find(GutterView.self, in: scrollView) else {
            if attempt < 40 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.attach(attempt: attempt + 1) }
            }
            return
        }
        // A sibling floating over the gutter, not a subview of it: inside the gutter (layer-backed,
        // redrawn on demand) a subview stops its line numbers from drawing.
        let overlay = Overlay(frame: gutter.frame)
        overlay.wantsLayer = true
        overlay.layer?.backgroundColor = .clear
        overlay.owner = self
        scrollView.addFloatingSubview(overlay, for: .horizontal)
        gutter.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: gutter, queue: .main) { [weak overlay, weak gutter] _ in
            MainActor.assumeIsolated {
                guard let overlay, let gutter else { return }
                overlay.frame = CGRect(x: gutter.frame.minX, y: gutter.frame.minY, width: gutter.frame.width - 12, height: gutter.frame.height)
                overlay.needsDisplay = true
            }
        }
        overlay.frame = CGRect(x: gutter.frame.minX, y: gutter.frame.minY, width: max(gutter.frame.width - 12, 0), height: gutter.frame.height)
        self.overlay = overlay
        showExecutionLine()
    }

    private static func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let match = view as? T { return match }
        for subview in view.subviews { if let match = find(type, in: subview) { return match } }
        return nil
    }

    fileprivate func line(atY y: CGFloat) -> Int? {
        controller?.textView.layoutManager.textLineForPosition(y).map { $0.index + 1 }
    }

    fileprivate func rect(forLine line: Int) -> CGRect? {
        guard let position = controller?.textView.layoutManager.textLineForIndex(line - 1) else { return nil }
        return CGRect(x: 0, y: position.yPos, width: 0, height: position.height)
    }

    private func showExecutionLine() {
        overlay?.needsDisplay = true
        guard let controller, let manager = controller.textView.emphasisManager else { return }
        guard let line = executionLine, let position = controller.textView.layoutManager.textLineForIndex(line - 1) else {
            manager.removeEmphases(for: "execution")
            return
        }
        let color = NSColor.systemGreen.withAlphaComponent(0.22)
        manager.replaceEmphases([Emphasis(range: position.range, style: .outline(color: color, fill: true))], for: "execution")
    }

    /// The transparent view over the gutter.
    final class Overlay: NSView {
        weak var owner: BreakpointGutter?

        override var isFlipped: Bool { true }

        override func mouseDown(with event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            guard let owner, let line = owner.line(atY: point.y) else { return }
            owner.onToggle(line)
        }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .pointingHand)
        }

        override func draw(_ dirtyRect: NSRect) {
            guard let owner else { return }
            let width = bounds.width
            for line in owner.lines {
                guard let row = owner.rect(forLine: line), row.intersects(dirtyRect.insetBy(dx: 0, dy: -40)) else { continue }
                Self.arrow(in: CGRect(x: 2, y: row.minY + 1, width: width - 2, height: row.height - 2))
                    .fill(with: NSColor.systemBlue.withAlphaComponent(0.55))
            }
            if let line = owner.executionLine, let row = owner.rect(forLine: line) {
                let arrow = Self.arrow(in: CGRect(x: 2, y: row.minY + 1, width: width - 2, height: row.height - 2))
                arrow.fill(with: NSColor.systemGreen.withAlphaComponent(0.6))
            }
        }

        /// Xcode's breakpoint shape: a rounded bar with a pointed right end.
        private static func arrow(in rect: CGRect) -> NSBezierPath {
            let tip: CGFloat = min(7, rect.height / 2)
            let path = NSBezierPath()
            path.move(to: CGPoint(x: rect.minX + 3, y: rect.minY))
            path.line(to: CGPoint(x: rect.maxX - tip, y: rect.minY))
            path.line(to: CGPoint(x: rect.maxX, y: rect.midY))
            path.line(to: CGPoint(x: rect.maxX - tip, y: rect.maxY))
            path.line(to: CGPoint(x: rect.minX + 3, y: rect.maxY))
            path.appendArc(from: CGPoint(x: rect.minX, y: rect.maxY), to: CGPoint(x: rect.minX, y: rect.maxY - 3), radius: 3)
            path.line(to: CGPoint(x: rect.minX, y: rect.minY + 3))
            path.appendArc(from: CGPoint(x: rect.minX, y: rect.minY), to: CGPoint(x: rect.minX + 3, y: rect.minY), radius: 3)
            path.close()
            return path
        }
    }
}

private extension NSBezierPath {
    func fill(with color: NSColor) {
        color.setFill()
        fill()
    }
}
