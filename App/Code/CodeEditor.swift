import AppKit
import CodeEditLanguages
@preconcurrency import CodeEditSourceEditor
@preconcurrency import CodeEditTextView
import SwiftUI

/// The code editor: CodeEditSourceEditor (tree-sitter highlighting, line numbers, find,
/// bracket matching, code folding), with the QNX-specific calls marked on top.
///
/// The text binding only flows out of the editor, so callers give each file its own editor
/// with `.id(file)`.
struct CodeEditor: View {
    @Binding var text: String
    let file: URL
    /// Set to a line number to scroll there and select it; the editor sets it back to nil.
    @Binding var jumpToLine: Int?
    /// From Settings; passing it makes SwiftUI update the editor when it changes.
    var fontSize: Double = 13
    /// Headers of the QNX SDP open read-only.
    var isEditable = true
    /// clangd for the project, when it runs.
    var session: ClangdSession?
    /// Breakpoint lines in this file (1-based), and where the debugger is stopped in it.
    var breakpoints: Set<Int> = []
    var executionLine: Int?
    var onToggleBreakpoint: (Int) -> Void = { _ in }

    @State private var state = SourceEditorState(cursorPositions: [CursorPosition(line: 1, column: 1)])
    @State private var jumper = EditorJumper()
    @State private var highlighter: QNXHighlighter
    @State private var bridge: ClangdBridge
    @State private var gutter = BreakpointGutter()
    @Environment(\.colorScheme) private var colorScheme

    init(text: Binding<String>, file: URL, jumpToLine: Binding<Int?>, fontSize: Double = 13,
         isEditable: Bool = true, session: ClangdSession? = nil, onOpenLocation: @escaping (URL, Int) -> Void = { _, _ in },
         breakpoints: Set<Int> = [], executionLine: Int? = nil, onToggleBreakpoint: @escaping (Int) -> Void = { _ in }) {
        self.breakpoints = breakpoints
        self.executionLine = executionLine
        self.onToggleBreakpoint = onToggleBreakpoint
        _text = text
        self.file = file
        _jumpToLine = jumpToLine
        self.fontSize = fontSize
        self.isEditable = isEditable
        self.session = session
        _highlighter = State(initialValue: QNXHighlighter(kind: .init(file: file)))
        _bridge = State(initialValue: ClangdBridge(file: file, session: session, onOpen: onOpenLocation))
    }

    private var usesClangd: Bool { session != nil && FileNode.isSource(file) }

    private var language: CodeLanguage {
        switch file.pathExtension.lowercased() {
        case "c", "h": .c
        case "cpp", "hpp", "cc", "cxx": .cpp
        case "sh": .bash
        case "md": .markdown
        default: .detectLanguageFrom(url: file)
        }
    }

    var body: some View {
        SourceEditor(
            $text,
            language: language,
            configuration: SourceEditorConfiguration(
                appearance: .init(theme: .qMora(dark: colorScheme == .dark),
                                  font: .monospacedSystemFont(ofSize: fontSize, weight: .regular),
                                  lineHeightMultiple: 1.25,
                                  wrapLines: false),
                behavior: .init(isEditable: isEditable, indentOption: .spaces(count: 4)),
                peripherals: .init(showMinimap: true, codeSuggestionTriggerCharacters: [".", ">", ":"])
            ),
            state: $state,
            highlightProviders: [highlighter, TreeSitterClient()],
            coordinators: usesClangd ? [jumper, bridge, gutter] : [jumper, gutter],
            completionDelegate: usesClangd && isEditable ? bridge : nil,
            jumpToDefinitionDelegate: usesClangd ? bridge : nil
        )
        .onChange(of: isEditable ? session?.issues(for: file) ?? [] : [], initial: true) { _, issues in
            bridge.show(issues)
        }
        .onDisappear { session?.close(file) }
        .onChange(of: breakpoints, initial: true) { _, lines in gutter.lines = lines }
        .onChange(of: executionLine, initial: true) { _, line in
            gutter.executionLine = line
            if let line {
                jumper.onScroll = { origin in state.scrollPosition = origin }
                jumper.select(line: line, wholeLine: false)
            }
        }
        .onAppear { gutter.onToggle = onToggleBreakpoint }
        .onChange(of: jumpToLine, initial: true) { _, line in
            guard let line else { return }
            jumper.onScroll = { origin in state.scrollPosition = origin }
            jumper.select(line: line)
            DispatchQueue.main.async { jumpToLine = nil }
        }
    }
}

/// Keeps the editor's controller so a line can be selected and scrolled into view.
@MainActor
final class EditorJumper: @preconcurrency TextViewCoordinator {
    private weak var controller: TextViewController?
    /// Tells SourceEditor's state where the view scrolled to; otherwise its next update puts
    /// the scroll back where the state last saw it.
    var onScroll: (CGPoint) -> Void = { _ in }

    func prepareCoordinator(controller: TextViewController) {
        self.controller = controller
    }

    /// A newly opened file is not on screen or laid out yet: try again shortly, for up to 3 s.
    /// `wholeLine` selects the line (a jump from the QNX panel); without it the cursor goes to
    /// the line's start (the debugger's current line, which has its own green band).
    func select(line: Int, wholeLine: Bool = true, attempt: Int = 0) {
        guard let controller, controller.textView.window != nil,
              controller.textView.layoutManager.textLineForIndex(max(line - 1, 0)) != nil else {
            guard attempt < 30 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                self?.select(line: line, wholeLine: wholeLine, attempt: attempt + 1)
            }
            return
        }
        if attempt > 0 {
            // Give the first layout pass a moment before scrolling far down.
            DispatchQueue.main.async { [weak self] in self?.apply(line: line, wholeLine: wholeLine) }
        } else {
            apply(line: line, wholeLine: wholeLine)
        }
    }

    private func apply(line: Int, wholeLine: Bool) {
        guard let controller, let position = controller.textView.layoutManager.textLineForIndex(max(line - 1, 0)) else { return }
        controller.setCursorPositions([CursorPosition(range: wholeLine ? position.range : NSRange(location: position.range.location, length: 0))])
        controller.view.window?.makeFirstResponder(controller.textView)
        controller.textView.scrollToRange(position.range, center: true)
        // What SourceEditor does after it scrolls, so line numbers and colours follow.
        let clip = controller.scrollView.contentView
        controller.scrollView.reflectScrolledClipView(clip)
        NotificationCenter.default.post(name: NSView.frameDidChangeNotification, object: controller.textView)
        NotificationCenter.default.post(name: NSView.boundsDidChangeNotification, object: clip)
        onScroll(clip.bounds.origin)
    }
}

extension EditorTheme {
    /// Close to Xcode's default themes, with QNX calls (the `attributes` slot) in bold teal.
    /// Colours are resolved to fixed sRGB values for the given mode: the package reads their
    /// components (the minimap checks the background's brightness), which throws on the
    /// system's dynamic colours.
    static func qMora(dark: Bool) -> EditorTheme {
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        func fixed(_ color: NSColor) -> NSColor {
            var result = color
            appearance.performAsCurrentDrawingAppearance {
                result = color.usingColorSpace(.sRGB) ?? color
            }
            return result
        }
        func a(_ color: NSColor, bold: Bool = false, italic: Bool = false) -> Attribute {
            Attribute(color: fixed(color), bold: bold, italic: italic)
        }
        return EditorTheme(
            text: a(.textColor),
            insertionPoint: fixed(.controlAccentColor),
            invisibles: a(.tertiaryLabelColor),
            background: fixed(.textBackgroundColor),
            lineHighlight: fixed(dark ? NSColor.white.withAlphaComponent(0.05) : NSColor.black.withAlphaComponent(0.04)),
            selection: fixed(.selectedTextBackgroundColor),
            keywords: .init(color: dark ? NSColor(red: 0.99, green: 0.37, blue: 0.64, alpha: 1)
                                        : NSColor(red: 0.61, green: 0.14, blue: 0.58, alpha: 1), bold: true),
            commands: .init(color: dark ? NSColor(red: 0.40, green: 0.72, blue: 0.85, alpha: 1)
                                        : NSColor(red: 0.20, green: 0.42, blue: 0.53, alpha: 1)),
            types: .init(color: dark ? NSColor(red: 0.36, green: 0.85, blue: 1.0, alpha: 1)
                                     : NSColor(red: 0.04, green: 0.31, blue: 0.47, alpha: 1)),
            attributes: a(.systemTeal, bold: true),
            variables: .init(color: dark ? NSColor(red: 0.40, green: 0.72, blue: 0.85, alpha: 1)
                                         : NSColor(red: 0.20, green: 0.42, blue: 0.53, alpha: 1)),
            values: a(.systemOrange),
            numbers: .init(color: dark ? NSColor(red: 0.82, green: 0.75, blue: 0.50, alpha: 1)
                                       : NSColor(red: 0.11, green: 0.0, blue: 0.81, alpha: 1)),
            strings: .init(color: dark ? NSColor(red: 0.99, green: 0.42, blue: 0.36, alpha: 1)
                                       : NSColor(red: 0.77, green: 0.10, blue: 0.09, alpha: 1)),
            characters: .init(color: dark ? NSColor(red: 0.82, green: 0.75, blue: 0.50, alpha: 1)
                                          : NSColor(red: 0.11, green: 0.0, blue: 0.81, alpha: 1)),
            comments: .init(color: dark ? NSColor(red: 0.42, green: 0.47, blue: 0.53, alpha: 1)
                                        : NSColor(red: 0.36, green: 0.42, blue: 0.47, alpha: 1), italic: true)
        )
    }
}

/// Runs before tree-sitter, so its marks win: the QNX calls in C files (as `typeAlternate`,
/// which the C grammar never uses, painted in teal by the theme), and a whole highlighting
/// for Makefiles, which have no tree-sitter grammar here.
@MainActor
final class QNXHighlighter: HighlightProviding {
    enum Kind {
        case c, makefile, other

        init(file: URL) {
            let name = file.lastPathComponent
            switch file.pathExtension.lowercased() {
            case "c", "h", "cpp", "hpp", "cc", "cxx": self = .c
            case "mk": self = .makefile
            default: self = name == "Makefile" || name == "makefile" || name == "GNUmakefile" ? .makefile : .other
            }
        }
    }

    let kind: Kind
    init(kind: Kind) { self.kind = kind }

    private static let qnx = try! NSRegularExpression(pattern: "\\b(\(QNXAPI.pattern))\\b")
    private static let makeComments = try! NSRegularExpression(pattern: "(^|[ \\t])#[^\\n]*", options: .anchorsMatchLines)
    private static let makeVariables = try! NSRegularExpression(pattern: "\\$\\(?[\\w@<^*]+\\)?|\\$\\{\\w+\\}")
    private static let makeKeywords = try! NSRegularExpression(pattern: "^[ \\t]*-?(include|ifeq|ifneq|ifdef|ifndef|else|endif|define|endef|export|override)\\b", options: .anchorsMatchLines)
    private static let makeTargets = try! NSRegularExpression(pattern: "^[\\w./%-]+(?=[ \\t]*::?(?!=))", options: .anchorsMatchLines)
    private static let makeAssign = try! NSRegularExpression(pattern: "^[ \\t]*[A-Za-z_][\\w.]*(?=[ \\t]*[:+?]?=)", options: .anchorsMatchLines)

    func setUp(textView: TextView, codeLanguage: CodeLanguage) {}

    func applyEdit(textView: TextView, range: NSRange, delta: Int,
                   completion: @escaping @MainActor (Result<IndexSet, Error>) -> Void) {
        // Every rule matches within one line: only the lines the edit touched change.
        let text = textView.string as NSString
        let location = min(max(range.location, 0), text.length)
        let length = min(max(range.length, 0), text.length - location)
        let lines = text.lineRange(for: NSRange(location: location, length: length))
        completion(.success(IndexSet(integersIn: lines.location..<NSMaxRange(lines))))
    }

    func queryHighlightsFor(textView: TextView, range: NSRange,
                            completion: @escaping @MainActor (Result<[HighlightRange], Error>) -> Void) {
        let text = textView.string
        let length = (text as NSString).length
        let range = NSIntersectionRange(range, NSRange(location: 0, length: length))
        // Earlier rules win where matches overlap.
        var rules: [(NSRegularExpression, CaptureName)] = []
        switch kind {
        case .c: rules = [(Self.qnx, .typeAlternate)]
        case .makefile:
            rules = [(Self.makeComments, .comment), (Self.makeVariables, .variable), (Self.makeKeywords, .keyword),
                     (Self.makeTargets, .function), (Self.makeAssign, .type)]
        case .other: break
        }
        var taken = IndexSet()
        var found: [HighlightRange] = []
        for (regex, capture) in rules {
            for match in regex.matches(in: text, range: range) {
                let r = match.range
                guard r.length > 0, !taken.intersects(integersIn: r.location..<NSMaxRange(r)) else { continue }
                taken.insert(integersIn: r.location..<NSMaxRange(r))
                found.append(HighlightRange(range: r, capture: capture))
            }
        }
        completion(.success(found.sorted { $0.range.location < $1.range.location }))
    }
}

