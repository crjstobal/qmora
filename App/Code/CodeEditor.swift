import AppKit
import SwiftUI

/// A plain-text code editor: monospaced, line numbers, light syntax colouring for C, shell
/// scripts and Makefiles, with QNX calls marked. Deliberately small: for serious editing the
/// Code view offers "Open in" any installed editor.
struct CodeEditor: NSViewRepresentable {
    @Binding var text: String
    let language: Language
    /// Set to a line number to scroll there and select it; the editor sets it back to nil.
    @Binding var jumpToLine: Int?
    /// From Preferences; passing it makes SwiftUI update the editor when it changes.
    var fontSize: Double = 13

    enum Language {
        case c, shell, makefile, plain

        init(file: URL) {
            switch file.pathExtension.lowercased() {
            case "c", "h", "cpp", "hpp", "cc": self = .c
            case "sh": self = .shell
            default: self = file.lastPathComponent == "Makefile" ? .makefile : .plain
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        let textView = scrollView.documentView as! NSTextView
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.font = Coordinator.font
        textView.textContainerInset = NSSize(width: 6, height: 8)
        textView.backgroundColor = .textBackgroundColor
        // Code does not wrap: long lines scroll sideways, as in any code editor.
        textView.isHorizontallyResizable = true
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = false
        textView.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude,
                                                       height: CGFloat.greatestFiniteMagnitude)
        scrollView.hasHorizontalScroller = true
        textView.string = text
        context.coordinator.highlight(textView)

        let ruler = LineNumberRuler(textView: textView)
        scrollView.verticalRulerView = ruler
        scrollView.hasVerticalRuler = true
        scrollView.rulersVisible = true
        scrollView.drawsBackground = true
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let textView = scrollView.documentView as! NSTextView
        context.coordinator.parent = self
        if textView.font?.pointSize != Coordinator.fontSize {
            textView.font = Coordinator.font
            context.coordinator.highlight(textView)
            scrollView.verticalRulerView?.needsDisplay = true
        }
        if textView.string != text {
            textView.string = text
            context.coordinator.highlight(textView)
            textView.scrollToBeginningOfDocument(nil)
            scrollView.verticalRulerView?.needsDisplay = true
        }
        if let line = jumpToLine {
            context.coordinator.select(line: line, in: textView)
            DispatchQueue.main.async { jumpToLine = nil }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: CodeEditor

        /// Size chosen in Preferences (13 by default).
        static var fontSize: CGFloat {
            let size = UserDefaults.standard.double(forKey: Preferences.editorFontSizeKey)
            return size >= 9 ? size : 13
        }
        static var font: NSFont { .monospacedSystemFont(ofSize: fontSize, weight: .regular) }
        static var boldFont: NSFont { .monospacedSystemFont(ofSize: fontSize, weight: .semibold) }

        private static let cKeywords = try! NSRegularExpression(pattern: "\\b(if|else|for|while|do|return|switch|case|break|continue|default|goto|struct|union|enum|typedef|static|const|volatile|extern|sizeof|inline|void|int|char|long|short|unsigned|signed|float|double|bool|size_t|ssize_t|uint64_t|int64_t|uint32_t|int32_t|uint8_t|pid_t|NULL|true|false)\\b")
        private static let shellKeywords = try! NSRegularExpression(pattern: "\\b(if|then|else|elif|fi|for|in|do|done|while|case|esac|echo|exit|export|local|sleep|kill|wait|cd)\\b")
        private static let numbers = try! NSRegularExpression(pattern: "\\b(0x[0-9a-fA-F]+|[0-9]+(\\.[0-9]+)?)\\b")
        private static let qnx = try! NSRegularExpression(pattern: "\\b(\(QNXAPI.pattern))\\b")
        private static let preprocessor = try! NSRegularExpression(pattern: "^[ \\t]*#[ \\t]*\\w+", options: .anchorsMatchLines)
        private static let strings = try! NSRegularExpression(pattern: "\"(\\\\.|[^\"\\\\\\n])*\"|'(\\\\.|[^'\\\\\\n])*'")
        private static let cComments = try! NSRegularExpression(pattern: "//[^\\n]*|/\\*[\\s\\S]*?\\*/")
        private static let hashComments = try! NSRegularExpression(pattern: "(^|[ \\t])#[^\\n]*", options: .anchorsMatchLines)
        private static let variables = try! NSRegularExpression(pattern: "\\$\\(?\\w+\\)?|\\$\\{\\w+\\}")

        init(_ parent: CodeEditor) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            parent.text = textView.string
            highlight(textView)
            textView.enclosingScrollView?.verticalRulerView?.needsDisplay = true
        }

        func highlight(_ textView: NSTextView) {
            guard let storage = textView.textStorage else { return }
            let text = storage.string
            let all = NSRange(location: 0, length: (text as NSString).length)
            func paint(_ regex: NSRegularExpression, _ color: NSColor, font: NSFont? = nil) {
                for match in regex.matches(in: text, range: all) {
                    storage.addAttribute(.foregroundColor, value: color, range: match.range)
                    if let font { storage.addAttribute(.font, value: font, range: match.range) }
                }
            }
            storage.beginEditing()
            storage.setAttributes([.font: Self.font, .foregroundColor: NSColor.textColor], range: all)
            switch parent.language {
            case .c:
                paint(Self.cKeywords, .systemPink)
                paint(Self.numbers, .systemYellow)
                paint(Self.qnx, .systemTeal, font: Self.boldFont)
                paint(Self.preprocessor, .systemOrange)
                paint(Self.strings, .systemRed)
                paint(Self.cComments, .secondaryLabelColor)
            case .shell, .makefile:
                paint(Self.shellKeywords, .systemPink)
                paint(Self.variables, .systemPurple)
                paint(Self.strings, .systemRed)
                paint(Self.hashComments, .secondaryLabelColor)
            case .plain:
                break
            }
            storage.endEditing()
        }

        func select(line: Int, in textView: NSTextView) {
            let ns = textView.string as NSString
            var location = 0
            var current = 1
            while current < line && location < ns.length {
                let range = ns.lineRange(for: NSRange(location: location, length: 0))
                location = NSMaxRange(range)
                current += 1
            }
            let range = ns.lineRange(for: NSRange(location: min(location, ns.length), length: 0))
            textView.window?.makeFirstResponder(textView)
            textView.setSelectedRange(range)
            textView.scrollRangeToVisible(range)
            textView.showFindIndicator(for: range)
        }
    }
}

/// Line numbers beside the editor.
final class LineNumberRuler: NSRulerView {
    private weak var textView: NSTextView?

    init(textView: NSTextView) {
        self.textView = textView
        super.init(scrollView: textView.enclosingScrollView, orientation: .verticalRuler)
        ruleThickness = 44
        clientView = textView
        NotificationCenter.default.addObserver(self, selector: #selector(refresh),
                                               name: NSView.boundsDidChangeNotification,
                                               object: textView.enclosingScrollView?.contentView)
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func refresh() { needsDisplay = true }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let textView, let layout = textView.layoutManager, let container = textView.textContainer else { return }
        NSColor.textBackgroundColor.setFill()
        bounds.fill()
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular),
            .foregroundColor: NSColor.tertiaryLabelColor,
        ]
        let text = textView.string as NSString
        let visible = textView.visibleRect
        let glyphs = layout.glyphRange(forBoundingRect: visible, in: container)
        let firstChar = layout.characterIndexForGlyph(at: glyphs.location)
        // Line number of the first visible character.
        var line = 1
        text.enumerateSubstrings(in: NSRange(location: 0, length: firstChar), options: [.byLines, .substringNotRequired]) { _, _, _, _ in
            line += 1
        }
        if firstChar == 0 { line = 1 }
        var index = firstChar
        let inset = textView.textContainerInset.height
        let offset = convert(NSPoint.zero, from: textView).y
        while index <= NSMaxRange(layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)) && index <= text.length {
            let lineRange = text.lineRange(for: NSRange(location: min(index, text.length), length: 0))
            let glyph = layout.glyphIndexForCharacter(at: min(lineRange.location, max(text.length - 1, 0)))
            var fragment = text.length == 0 ? .zero : layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            if text.length > 0 && lineRange.location == text.length { fragment = layout.extraLineFragmentRect }
            let label = "\(line)" as NSString
            let size = label.size(withAttributes: attributes)
            let y = fragment.minY + inset + offset + (fragment.height - size.height) / 2
            label.draw(at: NSPoint(x: ruleThickness - size.width - 8, y: y), withAttributes: attributes)
            if NSMaxRange(lineRange) == index || lineRange.length == 0 { break }
            index = NSMaxRange(lineRange)
            line += 1
        }
    }
}
