import AppKit
@preconcurrency import CodeEditSourceEditor
@preconcurrency import CodeEditTextView
import SwiftUI

/// Connects one open file in the editor to clangd: keeps clangd's copy in sync, offers its
/// completions, jumps to definitions (⌘-click, ⌃⌘J) and underlines the problems it finds.
@MainActor
final class ClangdBridge: @preconcurrency TextViewCoordinator, CodeSuggestionDelegate, @preconcurrency JumpToDefinitionDelegate {
    let file: URL
    private weak var session: ClangdSession?
    /// Opens another file at a line (1-based): a header, or a file of the project.
    private let onOpen: (URL, Int) -> Void
    private weak var controller: TextViewController?
    private var items: [CompletionItem] = []
    private var wordStart: Int?

    init(file: URL, session: ClangdSession?, onOpen: @escaping (URL, Int) -> Void) {
        self.file = file
        self.session = session
        self.onOpen = onOpen
    }

    // MARK: Sync

    func prepareCoordinator(controller: TextViewController) {
        self.controller = controller
        // The editor gets its text right after this: send it on the next turn.
        DispatchQueue.main.async { [weak self, weak controller] in
            guard let self, let controller else { return }
            self.session?.open(self.file, text: controller.text)
        }
    }

    func textViewDidChangeText(controller: TextViewController) {
        session?.change(file, text: controller.text)
    }

    // MARK: Problems

    func show(_ issues: [CodeIssue]) {
        guard let controller, let manager = controller.textView.emphasisManager else { return }
        let text = controller.text as NSString
        let emphases: [Emphasis] = issues.compactMap { issue in
            let start = text.offset(line: issue.line, character: issue.character)
            var end = text.offset(line: issue.endLine, character: issue.endCharacter)
            if end <= start { end = text.endOfWord(from: start) }
            let range = NSRange(location: start, length: max(1, end - start))
            guard NSMaxRange(range) <= text.length else { return nil }
            let color: NSColor = switch issue.severity {
            case .error: .systemRed
            case .warning: .systemYellow
            default: .systemBlue
            }
            return Emphasis(range: range, style: .underline(color: color))
        }
        manager.replaceEmphases(emphases, for: "clangd")
    }

    // MARK: Completion

    func completionTriggerCharacters() -> Set<String> { [".", ">", ":"] }

    func completionSuggestionsRequested(textView: TextViewController, cursorPosition: CursorPosition)
        async -> (windowPosition: CursorPosition, items: [CodeSuggestionEntry])? {
        guard let session else { return nil }
        let text = textView.text as NSString
        let cursor = cursorPosition.range.location
        guard cursor != NSNotFound, cursor <= text.length else { return nil }
        let start = text.startOfWord(before: cursor)
        // Only after a word, ".", "->" or "::": not after a space or a number.
        let previous = start > 0 ? text.substring(with: NSRange(location: start - 1, length: 1)) : ""
        guard cursor > start || [".", ">", ":"].contains(previous) else { return nil }
        if cursor > start, let first = text.substring(with: NSRange(location: start, length: 1)).unicodeScalars.first,
           CharacterSet.decimalDigits.contains(first) { return nil }
        let position = text.lspPosition(of: cursor)
        items = await session.completions(file, line: position.line, character: position.character)
        wordStart = start
        let shown = filtered(prefix: text.substring(with: NSRange(location: start, length: cursor - start)))
        guard !shown.isEmpty else { return nil }
        return (CursorPosition(range: NSRange(location: start, length: 0)), shown)
    }

    func completionOnCursorMove(textView: TextViewController, cursorPosition: CursorPosition) -> [CodeSuggestionEntry]? {
        guard let start = wordStart else { return nil }
        let text = textView.text as NSString
        let cursor = cursorPosition.range.location
        guard cursor != NSNotFound, cursor >= start, cursor <= text.length,
              text.startOfWord(before: cursor) == start else { return nil }
        let shown = filtered(prefix: text.substring(with: NSRange(location: start, length: cursor - start)))
        return shown.isEmpty ? nil : shown
    }

    func completionWindowApplyCompletion(item: CodeSuggestionEntry, textView: TextViewController, cursorPosition: CursorPosition?) {
        guard let suggestion = item as? Suggestion, let start = wordStart,
              let cursor = (cursorPosition ?? textView.cursorPositions.first)?.range.location,
              cursor != NSNotFound, cursor >= start else { return }
        textView.textView.replaceCharacters(in: NSRange(location: start, length: cursor - start),
                                            with: suggestion.item.insertText)
        wordStart = nil
    }

    func completionWindowDidClose() {
        wordStart = nil
    }

    /// clangd's own order, narrowed to what was typed: names that start with it first.
    private func filtered(prefix: String) -> [CodeSuggestionEntry] {
        let needle = prefix.lowercased()
        guard !needle.isEmpty else { return items.prefix(80).map(Suggestion.init) }
        let starts = items.filter { $0.filterText.lowercased().hasPrefix(needle) }
        let others = items.filter { !$0.filterText.lowercased().hasPrefix(needle) && $0.filterText.lowercased().containsInOrder(needle) }
        return (starts + others).prefix(80).map(Suggestion.init)
    }

    // MARK: Definitions

    func queryLinks(forRange range: NSRange, textView: TextViewController) async -> [JumpToDefinitionLink]? {
        guard let session else { return nil }
        let text = textView.text as NSString
        guard NSMaxRange(range) <= text.length else { return nil }
        let name = text.substring(with: range)
        let position = text.lspPosition(of: range.location)
        let locations = await session.definition(file, line: position.line, character: position.character)
        guard !locations.isEmpty else { return nil }
        return locations.map { location in
            JumpToDefinitionLink(url: location.url,
                                 targetRange: CursorPosition(line: location.line + 1, column: location.character + 1),
                                 typeName: name,
                                 sourcePreview: "\(location.url.lastPathComponent):\(location.line + 1)",
                                 documentation: nil,
                                 image: Image(systemName: "arrow.turn.down.right"))
        }
    }

    func openLink(link: JumpToDefinitionLink) {
        guard let url = link.url else { return }
        if url.standardizedFileURL == file.standardizedFileURL, let controller {
            let line = link.targetRange.start.line
            controller.setCursorPositions([CursorPosition(line: line, column: link.targetRange.start.column)],
                                          scrollToVisible: true)
        } else {
            onOpen(url, link.targetRange.start.line)
        }
    }
}

/// A clangd completion as the editor's suggestion list shows it.
private struct Suggestion: CodeSuggestionEntry {
    let item: CompletionItem

    var label: String { item.filterText }
    var detail: String? {
        // With --completion-style=detailed the label carries the parameters: "MsgSend(int coid, …)".
        let signature = item.label.hasPrefix(item.filterText) ? String(item.label.dropFirst(item.filterText.count)) : ""
        return [signature, item.detail].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: "  ")
    }
    var documentation: String? { item.documentation }
    var pathComponents: [String]? { nil }
    var targetPosition: CursorPosition? { nil }
    var sourcePreview: String? { nil }
    var deprecated: Bool { false }

    // LSP CompletionItemKind.
    var image: Image {
        switch item.kind {
        case 2, 3, 4: Image(systemName: "f.square")
        case 5, 10: Image(systemName: "p.square")
        case 6: Image(systemName: "v.square")
        case 7, 22: Image(systemName: "s.square")
        case 13, 20: Image(systemName: "e.square")
        case 14: Image(systemName: "k.square")
        case 21: Image(systemName: "number.square")
        case 25: Image(systemName: "t.square")
        default: Image(systemName: "chevron.left.forwardslash.chevron.right")
        }
    }

    var imageColor: Color {
        switch item.kind {
        case 2, 3, 4: .purple
        case 6, 5, 10: .teal
        case 7, 22, 25: .blue
        case 13, 20, 21: .orange
        case 14: .pink
        default: .secondary
        }
    }
}

private extension String {
    /// Whether the letters of `needle` appear in this string in order ("msnd" in "msgsend").
    func containsInOrder(_ needle: String) -> Bool {
        var rest = Substring(needle)
        for character in self where character == rest.first {
            rest = rest.dropFirst()
            if rest.isEmpty { return true }
        }
        return rest.isEmpty
    }
}

extension NSString {
    private static let identifier = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_"))

    private func isIdentifier(at index: Int) -> Bool {
        guard index >= 0, index < length, let scalar = Unicode.Scalar(character(at: index)) else { return false }
        return Self.identifier.contains(scalar)
    }

    func startOfWord(before offset: Int) -> Int {
        var index = offset
        while index > 0 && isIdentifier(at: index - 1) { index -= 1 }
        return index
    }

    func endOfWord(from offset: Int) -> Int {
        var index = offset
        while index < length && isIdentifier(at: index) { index += 1 }
        return index
    }

    /// LSP position (0-based line, UTF-16 column) of an offset.
    func lspPosition(of offset: Int) -> (line: Int, character: Int) {
        var line = 0
        var lineStart = 0
        let end = min(offset, length)
        for index in 0..<end where character(at: index) == 0x0A {
            line += 1
            lineStart = index + 1
        }
        return (line, end - lineStart)
    }

    /// Offset of an LSP position, clamped to the text.
    func offset(line: Int, character: Int) -> Int {
        var current = 0
        var index = 0
        while current < line && index < length {
            if self.character(at: index) == 0x0A { current += 1 }
            index += 1
        }
        return min(index + character, length)
    }
}
