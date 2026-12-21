// MessageBubble is from Mackarous/ConversationUI (commit e77c69e,
// Sources/ConversationUI/MessageBubble.swift), Copyright (c) 2024 Andrew Mackarous, MIT License. See
// THIRD_PARTY_NOTICES.md. Changed: Poki's message kinds, the tail corner on the last bubble of a run,
// 60 pt kept free on the far side of outgoing messages, and the colours: an outside agent's request
// in ink, and for ESP-376 your bubble in Poki's blue and Poki's words in a white bubble with a soft
// shadow; in your bubble the apps you named show as capsules, as in the message field. Poki's answer
// now fills the transcript width, with text in its bubble and tables and code in full-width blocks.
import SwiftUI
import UIKit

struct MessageBubble: View {
    /// Poki's words, yours, or an outside agent's request to Poki.
    enum Direction { case incoming, outgoing, guest }
    var direction: Direction
    var text: String
    /// The last bubble of its run has the small corner on its side.
    var tail: Bool
    @Environment(\.dynamicTypeSize) private var typeSize
    // Messages' own insets (iMessage's): a one line reply is one line tall, not three.
    @ScaledMetric(relativeTo: .body) private var verticalInset = 8.0
    @ScaledMetric(relativeTo: .body) private var horizontalInset = 13.0
    @ScaledMetric(relativeTo: .body) private var messageSize = 15.0
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Group {
            if direction == .incoming {
                incoming
            } else {
                outgoingRow
            }
        }
        .transaction { if direction == .incoming { $0.animation = nil } }
    }

    /// Poki's answer spans the width it is offered with an even small margin. Words keep the white
    /// chat bubble; tables and code sit as full-width cards of their own.
    private var incoming: some View {
        let parts = blocks
        return VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(parts.enumerated()), id: \.offset) { index, block in
                switch block {
                case .text(let words):
                    WrappedAnswerText(content: words)
                        .font(.system(size: messageSize, weight: .regular))
                        .tint(PokiTheme.brandInk)
                        .foregroundStyle(Color(.label))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, min(12, verticalInset))
                        .padding(.horizontal, min(18, horizontalInset))
                        .pokiBubble(tail: tail && index == parts.count - 1)
                case .table(let alignments, let rows):
                    AnswerTable(alignments: alignments, rows: rows)
                case .code(let language, let source):
                    AnswerCodeBlock(language: language, code: source)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, MessageBubbleLayout.assistantHorizontalMargin)
        .contextMenu { copyButton { UIPasteboard.general.string = text } }
    }

    private var outgoingRow: some View {
        HStack {
            Spacer(minLength: typeSize.isAccessibilitySize ? 16 : .messageInsetPadding)
            (direction == .outgoing ? withCapsules : Text(rendered))
                .font(.system(size: messageSize, weight: .regular))
                .accessibilityLabel(Text(verbatim: text))
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(direction == .guest ? Tint.onSolid : PokiTheme.onBrand)
                .padding(.vertical, min(12, verticalInset))
                .padding(.horizontal, min(18, horizontalInset))
                .background(direction == .guest ? Tint.solid : PokiTheme.brand, in: shape)
                // The bubble is one flat layer with its own outline, so the lifted copy of it (the
                // long press) is cut to the same outline and the small corner stays where it is.
                .clipShape(shape)
                .compositingGroup()
                .pokiShadow(.brand, cornerRadius: .cornerRadius, enabled: direction == .outgoing)
                .contentShape(.contextMenuPreview, shape)
                .contentShape(.interaction, shape)
                .contextMenu { copyButton { UIPasteboard.general.string = text } }
                .frame(maxWidth: typeSize.isAccessibilitySize ? .infinity : MessageBubbleLayout.outgoingBubbleMaxWidth, alignment: .trailing)
        }
    }

    private var blocks: [AnswerBlocks.Block] { AnswerBlocks.blocks(text) }

    private var rendered: AttributedString {
        direction == .incoming ? AnswerMarkdown.render(text) : AttributedString(text)
    }

    /// Your words with each app's name as its capsule; the words themselves are what was sent, and
    /// what Copy copies.
    private var withCapsules: Text {
        let segments = CapsuleText.segments(text)
        guard segments.contains(where: { if case .app = $0 { true } else { false } }) else { return Text(rendered) }
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(typeSize))
        let font = Typeface.messageUIFont(.body, compatibleWith: traits) ?? UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits)
        return segments.reduce(Text(verbatim: "")) { line, segment in
            switch segment {
            case .text(let words):
                return line + Text(verbatim: words)
            case .app(let app, let words):
                let data = PillTextAttachmentData(app: app, text: words, font: font, onAccent: true)
                guard let image = PillView.image(data, scale: displayScale, dark: scheme == .dark) else { return line + Text(verbatim: words) }
                return line + Text(Image(uiImage: image)).baselineOffset(data.baselineOffset)
            }
        }
    }

    private var shape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(topLeadingRadius: .cornerRadius, bottomLeadingRadius: .cornerRadius,
                               bottomTrailingRadius: tail ? .tailRadius : .cornerRadius,
                               topTrailingRadius: .cornerRadius, style: .continuous)
    }

    private func copyButton(copy: @escaping () -> Void) -> some View {
        Button(action: copy) {
            Label("Copy", systemImage: "doc.on.doc")
        }
    }
}

@MainActor
private enum AnswerMarkdown {
    private static let pendingLink = URL(string: "poki-pending-link:")!
    /// Each answer is parsed once: evicts the oldest batch instead of clearing the whole cache at 300.
    private static var cache: [String: AttributedString] = [:]
    private static var cacheOrder: [String] = []

    static func render(_ source: String) -> AttributedString {
        if let done = cache[source] { return done }
        let result = parse(source)
        if cache.count >= 300 {
            let dropCount = min(50, cacheOrder.count)
            for key in cacheOrder.prefix(dropCount) { cache.removeValue(forKey: key) }
            cacheOrder.removeFirst(dropCount)
        }
        cache[source] = result
        cacheOrder.append(source)
        return result
    }

    private static func parse(_ source: String) -> AttributedString {
        let source = stableMarkdown(source)
        guard let parsed = try? AttributedString(markdown: source, options: .init(interpretedSyntax: .full)) else {
            return AttributedString(source)
        }
        var result = AttributedString()
        var block: Int?
        var previousWasParagraph = false
        var lastItem: Int?
        for run in parsed.runs {
            let components = run.presentationIntent?.components ?? []
            let identity = components.first?.identity
            var piece = AttributedString(parsed[run.range])
            piece.presentationIntent = nil
            if identity != block {
                let isParagraph = components.count == 1 && components.first?.kind == .paragraph
                if !result.characters.isEmpty {
                    result.append(AttributedString(previousWasParagraph && isParagraph ? "\n\n" : "\n"))
                }
                block = identity
                previousWasParagraph = isParagraph
                let lists = components.filter {
                    switch $0.kind { case .orderedList, .unorderedList: true; default: false }
                }
                if let item = components.first(where: { if case .listItem = $0.kind { true } else { false } }) {
                    result.append(AttributedString(String(repeating: "  ", count: max(0, lists.count - 1))))
                    if item.identity != lastItem, case .listItem(let ordinal) = item.kind {
                        let ordered = lists.first.map { if case .orderedList = $0.kind { true } else { false } } ?? false
                        result.append(AttributedString(ordered ? "\(ordinal). " : "• "))
                    }
                    lastItem = item.identity
                } else {
                    lastItem = nil
                }
                if components.contains(where: { if case .blockQuote = $0.kind { true } else { false } }) {
                    result.append(AttributedString("▎ "))
                }
            }
            for component in components {
                switch component.kind {
                case .header:
                    piece.font = Font.alloMessage(.body, .semibold)
                case .codeBlock:
                    piece.font = Font.messageMonospaced(.body)
                case .blockQuote:
                    piece.foregroundColor = .secondary
                case .thematicBreak:
                    piece = AttributedString("────────")
                    piece.foregroundColor = .secondary
                default: break
                }
            }
            if run.inlinePresentationIntent?.contains(.code) == true { piece.font = Font.messageMonospaced(.body) }
            if run.link == pendingLink {
                piece.link = nil
                piece.foregroundColor = Tint.blueText
            }
            result.append(piece)
        }
        return result
    }

    private static func stableMarkdown(_ source: String) -> String {
        var fence: String?
        return source.components(separatedBy: "\n").map { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let open = fence {
                if trimmed.hasPrefix(open), trimmed.dropFirst(open.count).allSatisfy(\.isWhitespace) {
                    fence = nil
                } else if !trimmed.isEmpty, trimmed.count < open.count, trimmed.allSatisfy({ $0 == open.first }) {
                    return ""
                }
                return line
            }
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                fence = String(trimmed.prefix(while: { $0 == trimmed.first }))
                return line
            }
            if trimmed.hasPrefix("|") {
                let cells = trimmed.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
                if cells.allSatisfy({ $0.allSatisfy { "-: ".contains($0) } }) { return "" }
                return cells.filter { !$0.isEmpty }.map(stableInline).joined(separator: "  ·  ") + "  "
            }
            if ["-", "--", "+", "`", "``", "~", "~~"].contains(trimmed) { return "" }
            if trimmed.count >= 3, trimmed.allSatisfy({ $0 == "*" || $0 == "_" || $0 == " " }) {
                return line
            }
            let stable = stableInline(line)
            // Full Markdown parsing folds soft breaks into spaces. Keep chat lines as hard breaks.
            if trimmed.isEmpty || line.hasPrefix("    ") || line.hasPrefix("\t") || stable.hasSuffix("\\") {
                return stable
            }
            return stable + "  "
        }.joined(separator: "\n")
    }

    private struct Delimiter {
        var character: Character
        var count: Int
        var text: String { String(repeating: String(character), count: count) }
    }

    // Complete only the display copy. The next token must not turn literal markers into styled words.
    private static func stableInline(_ source: String) -> String {
        let chars = Array(source)
        var result = ""
        var open: [Delimiter] = []
        var code: Int?
        var i = 0
        while i < chars.count {
            let char = chars[i]
            if let count = code {
                if char == "`" {
                    let end = chars[i...].prefix(while: { $0 == char }).count + i
                    if end - i == count { code = nil }
                    if end == chars.count, end - i < count { break }
                    result += String(chars[i..<end])
                    i = end
                } else {
                    result.append(char)
                    i += 1
                }
                continue
            }
            if char == "\\" {
                if i + 1 < chars.count { result += String(chars[i...i + 1]); i += 2 } else { i += 1 }
                continue
            }
            if char == "[" || (char == "!" && i + 1 < chars.count && chars[i + 1] == "[") {
                let start = i + (char == "!" ? 2 : 1)
                let close = chars[start...].firstIndex(of: "]")
                let label = String(chars[start..<(close ?? chars.count)])
                if let close, close + 1 < chars.count, chars[close + 1] == "(" {
                    var depth = 1
                    var end = close + 2
                    while end < chars.count, depth > 0 {
                        if chars[end] == "(" { depth += 1 }
                        if chars[end] == ")" { depth -= 1 }
                        end += 1
                    }
                    if depth == 0 {
                        result += "[" + stableInline(label) + String(chars[close..<end])
                        i = end
                        continue
                    }
                }
                if !label.isEmpty { result += "[" + stableInline(label) + "](\(pendingLink.absoluteString))" }
                i = close.map { $0 + 1 } ?? chars.count
                if i < chars.count, chars[i] == "(" { i = chars.count }
                continue
            }
            if char == "`" || char == "*" || char == "_" {
                let end = chars[i...].prefix(while: { $0 == char }).count + i
                let count = end - i
                if char == "_", i > 0, chars[i - 1].isLetter || chars[i - 1].isNumber,
                   end < chars.count, chars[end].isLetter || chars[end].isNumber {
                    result += String(chars[i..<end]); i = end; continue
                }
                if char == "`" {
                    if end < chars.count { code = count; result += String(chars[i..<end]) }
                } else if let last = open.last, last.character == char, i > 0, !chars[i - 1].isWhitespace {
                    if count >= last.count {
                        result += last.text
                        open.removeLast()
                        if count > last.count, end < chars.count {
                            let extra = Delimiter(character: char, count: count - last.count)
                            result += extra.text
                            open.append(extra)
                        }
                    } else if end < chars.count {
                        result += String(chars[i..<end])
                    }
                } else if end < chars.count, !chars[end].isWhitespace {
                    let delimiter = Delimiter(character: char, count: count)
                    result += delimiter.text
                    open.append(delimiter)
                } else if end < chars.count {
                    result += String(chars[i..<end])
                }
                i = end
                continue
            }
            result.append(char)
            i += 1
        }
        if let code { result += String(repeating: "`", count: code) }
        for delimiter in open.reversed() { result += delimiter.text }
        return result
    }

    /// One table cell: its words with their inline styles, completed as a line of text is while it streams.
    static func cell(_ source: String) -> AttributedString {
        let source = stableInline(source)
        guard let parsed = try? AttributedString(markdown: source, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else {
            return AttributedString(source)
        }
        var result = AttributedString()
        for run in parsed.runs {
            var piece = AttributedString(parsed[run.range])
            if run.inlinePresentationIntent?.contains(.code) == true { piece.font = Font.messageMonospaced(.subheadline) }
            if run.link == pendingLink {
                piece.link = nil
                piece.foregroundColor = Tint.blueText
            }
            result.append(piece)
        }
        return result
    }
}

/// An answer cut into its text, tables and fenced code blocks. A run of lines that start with `|`,
/// outside code, is a table once its second line is a delimiter row (`| --- | :---: |`). A closed
/// fence (```lang ... ``` or `~~~lang ... ~~~`) is its own code block; an unclosed fence and
/// ordinary indented text stay text. While the answer streams, the table it is becoming shows as soon
/// as its first line does, and a row being written shows the words it has so far: a pipe never shows,
/// and nothing jumps from text into a table. A finished answer whose last row has no closing pipe or
/// newline still shows that whole row.
@MainActor
enum AnswerBlocks {
    enum Block {
        case text(AttributedString)
        case table([RawTableColumnAlignment], [RawTableRow])
        case code(language: String?, source: String)
    }

    /// Each answer is cut once: evicts the oldest batch instead of clearing the whole cache at 300.
    private static var cache: [String: [Block]] = [:]
    private static var cacheOrder: [String] = []

    static func blocks(_ source: String) -> [Block] {
        if let done = cache[source] { return done }
        let markdown = source.replacingOccurrences(of: "\r\n", with: "\n")
        let result = split(markdown)
        if cache.count >= 300 {
            let dropCount = min(50, cacheOrder.count)
            for key in cacheOrder.prefix(dropCount) { cache.removeValue(forKey: key) }
            cacheOrder.removeFirst(dropCount)
        }
        cache[source] = result
        cacheOrder.append(source)
        return result
    }

    private static func split(_ source: String) -> [Block] {
        guard source.contains("|") || source.contains("```") || source.contains("~~~") else {
            return [.text(AnswerMarkdown.render(source))]
        }
        let lines = source.components(separatedBy: "\n")
        var blocks: [Block] = []
        var words: [String] = []
        func endWords() {
            let text = words.joined(separator: "\n")
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { blocks.append(.text(AnswerMarkdown.render(text))) }
            words = []
        }
        var i = 0
        while i < lines.count {
            let line = lines[i]
            let indentation = line.prefix(while: { $0 == " " }).count
            let isIndentedCode = line.hasPrefix("\t") || indentation > 3
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if !isIndentedCode, let fence = fenceOpening(trimmed) {
                if let close = closingFence(after: i, in: lines, fence: fence) {
                    endWords()
                    let language = fence.info.split(whereSeparator: \.isWhitespace).first.map(String.init)
                    let body = lines[(i + 1)..<close].joined(separator: "\n")
                    blocks.append(.code(language: language?.isEmpty == false ? language : nil, source: body))
                    i = close + 1
                    continue
                }
                // An unclosed fence stays text; the streaming renderer already hides its markers.
                words += lines[i...]
                break
            }
            if trimmed.hasPrefix("|") {
                var end = i
                while end < lines.count, lines[end].trimmingCharacters(in: .whitespaces).hasPrefix("|") { end += 1 }
                let run = lines[i..<end].map { $0.trimmingCharacters(in: .whitespaces) }
                // The source's last line may still be being written; a run followed only by the newline
                // that ended its last line may still get its delimiter row.
                let writing = end == lines.count
                let last = writing || (end == lines.count - 1 && lines[end].isEmpty)
                switch table(run, writing: writing, last: last) {
                case .table(let alignments, let rows):
                    endWords()
                    blocks.append(.table(alignments, rows))
                    i = end
                    continue
                case .notYet:
                    endWords()
                    i = end
                    continue
                case .text:
                    break
                }
                words += lines[i..<end]
                i = end
                continue
            }
            words.append(lines[i])
            i += 1
        }
        endWords()
        return blocks
    }

    private struct Fence {
        var character: Character
        var count: Int
        var info: String
    }

    /// A line that opens a fenced code block, with its fence character, length and info string.
    private static func fenceOpening(_ trimmed: String) -> Fence? {
        guard let first = trimmed.first, first == "`" || first == "~" else { return nil }
        let count = trimmed.prefix(while: { $0 == first }).count
        guard count >= 3 else { return nil }
        let rest = String(trimmed.dropFirst(count)).trimmingCharacters(in: .whitespaces)
        if first == "`", rest.contains("`") { return nil }
        return Fence(character: first, count: count, info: rest)
    }

    /// The closing fence for the block opened at `open`, if the answer contains one.
    private static func closingFence(after open: Int, in lines: [String], fence: Fence) -> Int? {
        guard open + 1 < lines.count else { return nil }
        for index in (open + 1)..<lines.count {
            let line = lines[index]
            let indentation = line.prefix(while: { $0 == " " }).count
            guard !line.hasPrefix("\t"), indentation <= 3 else { continue }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.first == fence.character, trimmed.count >= fence.count,
                  trimmed.allSatisfy({ $0 == fence.character }) else { continue }
            return index
        }
        return nil
    }

    private enum Run {
        case table([RawTableColumnAlignment], [RawTableRow])
        /// The first cell has no words yet.
        case notYet
        /// Not a table: the lines stay text.
        case text
    }

    private static func table(_ run: [String], writing: Bool, last: Bool) -> Run {
        let header = cells(run[0])
        if run.count >= 2, let alignments = delimiter(run[1], columns: header.count) {
            var rows = [header]
            for (offset, line) in run.dropFirst(2).enumerated() {
                let row = cells(line)
                if writing, offset == run.count - 3, row.allSatisfy(\.isEmpty) { continue }
                rows.append(row)
            }
            return .table(inferred(alignments, rows: rows, writing: writing), rows.map { row in
                RawTableRow(cells: (0..<header.count).map { RawTableCell(content: AnswerMarkdown.cell($0 < row.count ? row[$0] : "")) })
            })
        }
        // A header row, perhaps still being written, waiting for its delimiter row.
        guard last, run.count == 1 || (writing && run.count == 2 && run[1].allSatisfy({ "|:- ".contains($0) })) else { return .text }
        guard header.contains(where: { !$0.isEmpty }) else { return .notYet }
        return .table(Array(repeating: .none, count: header.count),
                      [RawTableRow(cells: header.map { RawTableCell(content: AnswerMarkdown.cell($0)) })])
    }

    /// A line's cells, without the outer pipes. `\|` stays in its cell.
    private static func cells(_ line: String) -> [String] {
        var body = Substring(line)
        if body.hasPrefix("|") { body = body.dropFirst() }
        if body.hasSuffix("|"), !body.hasSuffix("\\|") { body = body.dropLast() }
        var cells: [String] = []
        var cell = ""
        var escaped = false
        for char in body {
            if char == "|", !escaped {
                cells.append(cell)
                cell = ""
            } else {
                cell.append(char)
            }
            escaped = char == "\\" && !escaped
        }
        cells.append(cell)
        return cells.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    /// The columns' alignments from a delimiter row with one `---` per header cell; nil for any other line.
    private static func delimiter(_ line: String, columns: Int) -> [RawTableColumnAlignment]? {
        let parts = cells(line)
        guard parts.count == columns else { return nil }
        var alignments: [RawTableColumnAlignment] = []
        for part in parts {
            let dashes = part.drop { $0 == ":" }.reversed().drop { $0 == ":" }
            guard !dashes.isEmpty, dashes.allSatisfy({ $0 == "-" }) else { return nil }
            switch (part.hasPrefix(":"), part.hasSuffix(":")) {
            case (true, true): alignments.append(.center)
            case (false, true): alignments.append(.right)
            case (true, false): alignments.append(.left)
            case (false, false): alignments.append(.none)
            }
        }
        return alignments
    }

    /// A column the delimiter row leaves unaligned is right-aligned when every value in it is a number:
    /// a price, an amount with its unit, a time. A dash or N/A says nothing either way, and neither does
    /// a cell still being written that has no digit yet.
    private static func inferred(_ alignments: [RawTableColumnAlignment], rows: [[String]], writing: Bool) -> [RawTableColumnAlignment] {
        alignments.enumerated().map { column, alignment in
            guard alignment == .none else { return alignment }
            var values: [String] = []
            for (r, row) in rows.enumerated().dropFirst() where column < row.count {
                let value = row[column]
                if ["", "-", "–", "—", "N/A", "n/a", "NA", "?"].contains(value) { continue }
                let open = writing && r == rows.count - 1 && column == row.count - 1
                if open && !value.contains(where: \.isNumber) { continue }
                values.append(value)
            }
            return !values.isEmpty && values.allSatisfy(isNumber) ? .right : .none
        }
    }

    private static func isNumber(_ value: String) -> Bool {
        let plain = value.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
        guard plain.contains(where: \.isNumber) else { return false }
        let rest = plain.filter { !$0.isNumber && !$0.isWhitespace && !"$€£¥￥₩₹.,%+-−–~≈/:()×*".contains($0) }
        return rest.count <= 3
    }
}

/// A table in Poki's answer, in the GitHub theme's table style (Theme+GitHub.swift) on the system's
/// colours. It always lives inside its own horizontal scroll container, so a wide table never clips
/// its right columns: the table keeps its natural width inside the scroll view, and the container
/// shows a scroll indicator and a trailing fade while more columns wait to the right.
private struct AnswerTable: View {
    var alignments: [RawTableColumnAlignment]
    var rows: [RawTableRow]

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        HorizontalScrollArea(fadeColor: Color(.secondarySystemGroupedBackground)) {
            table.fixedSize(horizontal: true, vertical: false)
        }
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color(.separator), lineWidth: 1))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var table: some View {
        TableView(columnAlignments: alignments, rows: rows)
            .font(.alloMessage(.subheadline))
            .markdownTableBorderStyle(.init(.insideBorders, color: Color(.separator)))
            .markdownTableBackgroundStyle(.alternatingRows(Color.clear, Color(.quaternarySystemFill), header: Color(.tertiarySystemFill)))
    }
}

/// A fenced code block in Poki's answer: its own full-width card, horizontally scrollable so long
/// lines are never clipped, with its language, a copy button, and expand/collapse for long snippets.
private struct AnswerCodeBlock: View {
    var language: String?
    var code: String
    @State private var expanded = false

    private var collapsible: Bool { MessageBubbleLayout.isCodeCollapsible(code) }
    private var visible: String { MessageBubbleLayout.visibleCode(code, expanded: expanded) }
    private var languageLabel: String {
        guard let language, !language.isEmpty else { return "CODE" }
        return language.uppercased()
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text(verbatim: languageLabel)
                    .font(.messageMonospaced(.caption2, .semibold))
                    .foregroundStyle(Color(.secondaryLabel))
                    .lineLimit(1)
                Spacer(minLength: 4)
                if collapsible {
                    Button {
                        withAnimation(.snappy(duration: 0.2)) { expanded.toggle() }
                    } label: {
                        Label {
                            Text(verbatim: expanded ? "Collapse" : "Show all")
                        } icon: {
                            Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        }
                            .font(.alloMessage(.caption, .medium))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Tint.blueText)
                    .accessibilityLabel(Text(verbatim: expanded ? "Collapse code" : "Show all code"))
                }
                Button {
                    UIPasteboard.general.string = code
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.caption.weight(.medium))
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color(.secondaryLabel))
                .accessibilityLabel(Text("Copy"))
            }
            .padding(.leading, 12)
            .padding(.trailing, 8)
            .padding(.vertical, 6)
            .background(Color(.tertiarySystemFill))
            Divider().opacity(0.5)
            HorizontalScrollArea(fadeColor: Color(.secondarySystemGroupedBackground)) {
                Text(verbatim: visible)
                    .font(.messageMonospaced(.footnote))
                    .foregroundStyle(Color(.label))
                    .fixedSize(horizontal: true, vertical: true)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .accessibilityLabel(Text(verbatim: visible))
            }
        }
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color(.separator), lineWidth: 1))
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct HorizontalContentWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// A horizontal scroll view that reports its own overflow, showing scroll indicators and a fade at
/// each edge where more content waits. Both tables and code blocks choose their own fade colour so
/// the gradient melts into their card background.
private struct HorizontalScrollArea<Content: View>: View {
    var fadeColor: Color
    var showsIndicators: Bool = MessageBubbleLayout.showsHorizontalScrollIndicators
    @ViewBuilder var content: () -> Content
    @State private var viewportWidth: CGFloat = 0
    @State private var contentWidth: CGFloat = 0
    @State private var offset: CGFloat = 0

    private var edges: HorizontalScrollEdges {
        MessageBubbleLayout.scrollEdges(offset: offset, contentWidth: contentWidth, viewportWidth: viewportWidth)
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: showsIndicators) {
            content()
                .background {
                    GeometryReader { proxy in
                        Color.clear.preference(key: HorizontalContentWidthKey.self, value: proxy.size.width)
                    }
                }
        }
        .scrollIndicators(showsIndicators ? .visible : .hidden, axes: .horizontal)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .onPreferenceChange(HorizontalContentWidthKey.self) { width in
            if contentWidth != width { contentWidth = width }
        }
        .background {
            GeometryReader { proxy in
                Color.clear
                    .onAppear { viewportWidth = proxy.size.width }
                    .onChange(of: proxy.size.width) { _, width in viewportWidth = width }
            }
        }
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            geometry.contentOffset.x
        } action: { _, newOffset in
            offset = newOffset
        }
        .overlay(alignment: .leading) {
            if edges.showsLeadingFade { fade(leading: true) }
        }
        .overlay(alignment: .trailing) {
            if edges.showsTrailingFade { fade(leading: false) }
        }
        .scrollsSideways()
    }

    private func fade(leading: Bool) -> some View {
        LinearGradient(colors: [fadeColor.opacity(0), fadeColor],
                       startPoint: leading ? .trailing : .leading,
                       endPoint: leading ? .leading : .trailing)
            .frame(width: MessageBubbleLayout.scrollFadeWidth)
            .allowsHitTesting(false)
    }
}

/// Answer text that breaks long English words, URLs and paths at any character. The break
/// opportunities are zero-width spaces in the display copy only; accessibility and Copy keep the
/// original words.
struct WrappedAnswerText: View {
    var content: AttributedString

    var body: some View {
        Text(AnswerTextBreaker.breakable(content))
            .lineLimit(nil)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(Text(verbatim: AnswerTextBreaker.plain(content)))
    }
}

/// Break-anywhere text helpers shared by answer paragraphs and table cells.
enum AnswerTextBreaker {
    static let zeroWidthSpace: Character = "\u{200B}"
    private static let zeroWidthSpaceString = String(zeroWidthSpace)

    static func isCJK(_ character: Character) -> Bool {
        character.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x2E80...0x9FFF, 0xAC00...0xD7AF, 0xF900...0xFAFF, 0xFE30...0xFE4F, 0x20000...0x2FA1F:
                return true
            default:
                return false
            }
        }
    }

    static func isBreakableRunCharacter(_ character: Character) -> Bool {
        if character.isWhitespace || character == zeroWidthSpace { return false }
        return !isCJK(character)
    }

    /// Inserts a zero-width break opportunity between characters of long unbroken tokens.
    static func breakable(_ text: String) -> String {
        let threshold = MessageBubbleLayout.longTokenBreakThreshold
        var result = ""
        var token: [Character] = []
        func flush() {
            defer { token.removeAll(keepingCapacity: true) }
            guard token.count > threshold else {
                result.append(contentsOf: token)
                return
            }
            for index in token.indices {
                result.append(token[index])
                if index < token.index(before: token.endIndex) { result += zeroWidthSpaceString }
            }
        }
        for character in text {
            if isBreakableRunCharacter(character) {
                token.append(character)
            } else {
                flush()
                result.append(character)
            }
        }
        flush()
        return result
    }

    static func breakable(_ source: AttributedString) -> AttributedString {
        var result = AttributedString()
        for run in source.runs {
            let slice = source[run.range]
            let text = String(slice.characters)
            let broken = breakable(text)
            if broken == text {
                result.append(slice)
            } else {
                let attributes = run.attributes
                for character in broken {
                    var piece = AttributedString(String(character))
                    piece.mergeAttributes(attributes)
                    result.append(piece)
                }
            }
        }
        return result
    }

    static func plain(_ source: AttributedString) -> String {
        String(source.characters)
    }
}

/// The scroll state of a horizontally scrolling block: which edges hide more content.
struct HorizontalScrollEdges: Equatable {
    var hasOverflow: Bool
    var showsLeadingFade: Bool
    var showsTrailingFade: Bool

    static let none = HorizontalScrollEdges(hasOverflow: false, showsLeadingFade: false, showsTrailingFade: false)
}

/// Layout metrics and pure decisions for message bubbles and answer blocks, kept testable apart from
/// the views.
enum MessageBubbleLayout {
    /// Even margin around Poki's answer inside the transcript column (the bubble fills the rest).
    static let assistantHorizontalMargin: CGFloat = 10
    /// The outgoing bubble's cap (unchanged from the original conversation layout).
    static let outgoingBubbleMaxWidth: CGFloat = 320
    static let scrollFadeWidth: CGFloat = 24
    static let scrollEpsilon: CGFloat = 1
    static let showsHorizontalScrollIndicators = true
    static let tableAlwaysWrapsInHorizontalScroll = true
    /// The header row stays the top, emphasized row of the table viewport.
    static let tablePinsHeaderRow = true
    /// A true frozen first column needs the table to own vertical scrolling; rows stay in one grid.
    static let tablePinsFirstColumn = false
    static let codeCollapsedLineLimit = 14
    static let longTokenBreakThreshold = 12

    /// Width of Poki's bubble inside a container of the given width (before outer row insets).
    static func assistantBubbleWidth(in containerWidth: CGFloat) -> CGFloat {
        max(0, containerWidth - assistantHorizontalMargin * 2)
    }

    /// Which fade edges a horizontal scroll view shows for its current geometry.
    static func scrollEdges(offset: CGFloat, contentWidth: CGFloat, viewportWidth: CGFloat) -> HorizontalScrollEdges {
        guard viewportWidth > 0, contentWidth > viewportWidth + scrollEpsilon else { return .none }
        let maxOffset = contentWidth - viewportWidth
        let clamped = min(max(offset, 0), maxOffset)
        let remaining = maxOffset - clamped
        return HorizontalScrollEdges(hasOverflow: true,
                                     showsLeadingFade: clamped > scrollEpsilon,
                                     showsTrailingFade: remaining > scrollEpsilon)
    }

    static func isCodeCollapsible(_ code: String, lineLimit: Int = MessageBubbleLayout.codeCollapsedLineLimit) -> Bool {
        code.components(separatedBy: "\n").count > lineLimit
    }

    static func visibleCode(_ code: String, expanded: Bool, lineLimit: Int = MessageBubbleLayout.codeCollapsedLineLimit) -> String {
        let lines = code.components(separatedBy: "\n")
        guard !expanded, lines.count > lineLimit else { return code }
        return lines.prefix(lineLimit).joined(separator: "\n") + "\n…"
    }
}

extension CGFloat {
    /// Every surface in the conversation (your bubble, Poki's, the task card, the approval and result
    /// cards) has this corner, so they read as one set.
    static let cornerRadius: CGFloat = 20
    static let tailRadius: CGFloat = 7
    static let messageInsetPadding: CGFloat = 60
}

extension View {
    /// Poki's bubble (ESP-376): the chat's surface, with the small corner on Poki's side.
    func pokiBubble(tail: Bool) -> some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: .cornerRadius, bottomLeadingRadius: tail ? .tailRadius : .cornerRadius,
                                           bottomTrailingRadius: .cornerRadius, topTrailingRadius: .cornerRadius, style: .continuous)
        return chatSurface(shape)
    }

    /// The one surface Poki's bubbles and the chat's cards share: the card's white with a soft shadow in
    /// light; in dark the card's grey with a hairline, where a shadow does not show. `edge` replaces
    /// the hairline for a card that has to stand out (a task that waits for you).
    func chatSurface<S: InsettableShape>(_ shape: S, edge: Color? = nil) -> some View {
        background(PokiTheme.surface, in: shape)
            .overlay(shape.strokeBorder(edge ?? PokiTheme.line, lineWidth: 1).allowsHitTesting(false))
            .clipShape(shape)
            .pokiShadow(.card, cornerRadius: .cornerRadius)
            .contentShape(.contextMenuPreview, shape)
            .contentShape(.interaction, shape)
    }
}

/// The chat's greys. The boards draw iMessage's light colours, which are iOS's own system colours, so
/// these follow them (and dark mode) instead of fixed values.
enum ChatColor {
    /// #E9E9EB on the board (iMessage's incoming bubble): systemGray5, #E5E5EA.
    static let incoming = Color(.systemGray5)
    /// #8E8E93: times, "Delivered", the grey notes, values.
    static let secondary = Color(.systemGray)
    /// #6B6B70: a step not done yet (Site.text2 on the board).
    static let pending = Color(.secondaryLabel)
    /// #34C759.
    static let green = Color(.systemGreen)
    /// #D1D1D6: the message field's edge.
    static let fieldEdge = Color(.systemGray4)
    /// #A1A1A6: the placeholder.
    static let placeholder = Color(.placeholderText)
    /// #C6C6C8: the header's bottom line and the rows' separators.
    static let separator = Color(.opaqueSeparator)
}
