import SwiftUI

/// The blocks of a Markdown message: paragraphs, headings, lists, task lists, quotes, tables and fenced code.
///
/// Inline syntax (emphasis, strikethrough, code, links, images) is left to `AttributedString`; image links keep their
/// alt text, as the desktop's Agent tab shows them. Anything this parser does not recognise stays a paragraph.
enum MarkdownBlock: Equatable, Sendable {
    enum TableAlignment: Equatable, Sendable {
        case leading
        case center
        case trailing
    }

    case paragraph(String)
    case heading(level: Int, text: String)
    case listItem(marker: String, text: String, indent: Int)
    case taskItem(isChecked: Bool, text: String, indent: Int)
    case quote(String)
    case code(language: String?, text: String)
    case table(header: [String], alignments: [TableAlignment], rows: [[String]])
    case rule

    static func parse(_ markdown: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        var code: (language: String?, fence: String, lines: [String])?

        func flush() {
            if !paragraph.isEmpty {
                blocks.append(.paragraph(paragraph.joined(separator: "\n")))
                paragraph = []
            }
        }

        let normalized = markdown.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var index = 0
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if var open = code {
                // A fence closes with at least as many of the same character and nothing after them.
                if trimmed.hasPrefix(open.fence), trimmed.allSatisfy({ $0 == open.fence.first }) {
                    blocks.append(.code(language: open.language, text: open.lines.joined(separator: "\n")))
                    code = nil
                } else {
                    open.lines.append(line)
                    code = open
                }
                index += 1
                continue
            }
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                flush()
                let fence = String(trimmed.prefix { $0 == trimmed.first })
                let language = trimmed.dropFirst(fence.count).trimmingCharacters(in: .whitespaces)
                code = (language.isEmpty ? nil : language, fence, [])
                index += 1
                continue
            }
            if trimmed.isEmpty {
                flush()
                index += 1
                continue
            }
            if let table = parseTable(in: lines, at: index) {
                flush()
                blocks.append(table.block)
                index = table.next
                continue
            }
            if !paragraph.isEmpty, let level = setextLevel(trimmed) {
                blocks.append(.heading(level: level, text: paragraph.joined(separator: "\n")))
                paragraph = []
                index += 1
                continue
            }
            if let match = trimmed.wholeMatch(of: /(#{1,6})\s+(.+?)\s*#*/) {
                flush()
                blocks.append(.heading(level: match.1.count, text: String(match.2)))
                index += 1
                continue
            }
            if trimmed.wholeMatch(of: /([-*_])(\s*\1){2,}/) != nil {
                flush()
                blocks.append(.rule)
                index += 1
                continue
            }
            let indent = line.prefix { $0 == " " }.count / 2
            if let match = trimmed.wholeMatch(of: /([-*+]|\d{1,3}[.)])\s+\[([ xX])\]\s+(.*)/) {
                flush()
                blocks.append(.taskItem(isChecked: match.2 != " ", text: String(match.3), indent: indent))
                index += 1
                continue
            }
            if let match = trimmed.wholeMatch(of: /([-*+]|\d{1,3}[.)])\s+(.*)/) {
                flush()
                let marker = String(match.1)
                blocks.append(.listItem(
                    marker: marker.first?.isNumber == true ? marker : "•", text: String(match.2), indent: indent))
                index += 1
                continue
            }
            if trimmed.hasPrefix(">") {
                flush()
                let text = trimmed.dropFirst().trimmingCharacters(in: .whitespaces)
                if case .quote(let previous)? = blocks.last {
                    blocks[blocks.count - 1] = .quote(previous + "\n" + text)
                } else {
                    blocks.append(.quote(text))
                }
                index += 1
                continue
            }
            // A line after a list item, indented, continues it.
            if paragraph.isEmpty, indent > 0, let last = blocks.last {
                switch last {
                case .listItem(let marker, let text, let level):
                    blocks[blocks.count - 1] = .listItem(
                        marker: marker, text: text + "\n" + trimmed, indent: level)
                    index += 1
                    continue
                case .taskItem(let isChecked, let text, let level):
                    blocks[blocks.count - 1] = .taskItem(
                        isChecked: isChecked, text: text + "\n" + trimmed, indent: level)
                    index += 1
                    continue
                default:
                    break
                }
            }
            paragraph.append(trimmed)
            index += 1
        }
        flush()
        if let open = code {
            // A message still being written can end inside a fence.
            blocks.append(.code(language: open.language, text: open.lines.joined(separator: "\n")))
        }
        return blocks
    }

    /// Inline Markdown as an attributed string, or the plain text when it does not parse.
    static func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)
        guard var string = try? AttributedString(markdown: text, options: options) else { return AttributedString(text) }
        for run in string.runs {
            // The desktop shows images as their alt text unless it has a local file preview, which the phone
            // cannot fetch yet: leave the text, drop the image link.
            if run.imageURL != nil { string[run.range].imageURL = nil }
            // The agent writes these: keep only web and mail links, so a tap never opens another app's scheme.
            if let url = run.link, !["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") {
                string[run.range].link = nil
            }
        }
        return string
    }

    // MARK: Tables

    private static func setextLevel(_ trimmed: String) -> Int? {
        if !trimmed.isEmpty, trimmed.allSatisfy({ $0 == "=" }) { return 1 }
        if !trimmed.isEmpty, trimmed.allSatisfy({ $0 == "-" }) { return 2 }
        return nil
    }

    private static func parseTable(in lines: [String], at index: Int) -> (block: MarkdownBlock, next: Int)? {
        guard index + 1 < lines.count else { return nil }
        let headerLine = lines[index]
        guard lineHasUnescapedPipe(headerLine) else { return nil }
        let header = tableCells(headerLine)
        guard !header.isEmpty, let alignments = tableAlignments(lines[index + 1]), alignments.count == header.count
        else { return nil }

        var rows: [[String]] = []
        var next = index + 2
        while next < lines.count {
            let line = lines[next]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || !lineHasUnescapedPipe(line) { break }
            let cells = tableCells(line)
            var row = Array(cells.prefix(header.count))
            if row.count < header.count { row += Array(repeating: "", count: header.count - row.count) }
            rows.append(row)
            next += 1
        }
        return (.table(header: header, alignments: alignments, rows: rows), next)
    }

    private static func lineHasUnescapedPipe(_ line: String) -> Bool {
        let characters = Array(line)
        var inCode = false
        var codeTicks = 0
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if character == "\\", !inCode {
                index += 2
                continue
            }
            if character == "`" {
                var run = 0
                while index + run < characters.count, characters[index + run] == "`" { run += 1 }
                if !inCode {
                    inCode = true
                    codeTicks = run
                } else if run == codeTicks {
                    inCode = false
                }
                index += run
                continue
            }
            if character == "|", !inCode { return true }
            index += 1
        }
        return false
    }

    private static func tableCells(_ line: String) -> [String] {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        let characters = Array(trimmed)
        var cells: [String] = []
        var current = ""
        var inCode = false
        var codeTicks = 0
        var trailingSeparator = false
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if character == "\\", !inCode, index + 1 < characters.count {
                current.append(character)
                current.append(characters[index + 1])
                trailingSeparator = false
                index += 2
                continue
            }
            if character == "`" {
                var run = 0
                while index + run < characters.count, characters[index + run] == "`" { run += 1 }
                current.append(contentsOf: repeatElement("`", count: run))
                if !inCode {
                    inCode = true
                    codeTicks = run
                } else if run == codeTicks {
                    inCode = false
                }
                trailingSeparator = false
                index += run
                continue
            }
            if character == "|", !inCode {
                cells.append(current)
                current = ""
                trailingSeparator = true
                index += 1
                continue
            }
            current.append(character)
            trailingSeparator = false
            index += 1
        }
        cells.append(current)
        if trimmed.hasPrefix("|"), cells.first == "", cells.count > 1 { cells.removeFirst() }
        if trailingSeparator, cells.count > 1 { cells.removeLast() }
        return cells.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func tableAlignments(_ line: String) -> [TableAlignment]? {
        guard lineHasUnescapedPipe(line) else { return nil }
        let cells = tableCells(line)
        guard !cells.isEmpty else { return nil }
        var alignments: [TableAlignment] = []
        for cell in cells {
            guard cell.wholeMatch(of: /:?-+:?/) != nil else { return nil }
            let left = cell.hasPrefix(":")
            let right = cell.hasSuffix(":")
            if left, right {
                alignments.append(.center)
            } else if right {
                alignments.append(.trailing)
            } else {
                alignments.append(.leading)
            }
        }
        return alignments
    }
}

/// A Markdown message laid out block by block.
struct MarkdownView: View {
    let blocks: [MarkdownBlock]

    init(_ markdown: String) {
        blocks = MarkdownBlock.parse(markdown)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                view(for: block)
            }
        }
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func view(for block: MarkdownBlock) -> some View {
        switch block {
        case .paragraph(let text):
            Text(MarkdownBlock.inline(text))
                .fixedSize(horizontal: false, vertical: true)
        case .heading(let level, let text):
            Text(MarkdownBlock.inline(text))
                .font(level <= 1 ? .title3.weight(.semibold) : level == 2 ? .headline : .subheadline.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
        case .listItem(let marker, let text, let indent):
            HStack(alignment: .firstTextBaseline) {
                Text(marker)
                    .monospacedDigit()
                    .foregroundStyle(BeutlTheme.textSecondary)
                    .frame(minWidth: 14, alignment: .trailing)
                Text(MarkdownBlock.inline(text))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(indent) * 16)
        case .taskItem(let isChecked, let text, let indent):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: isChecked ? "checkmark.square.fill" : "square")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(isChecked ? BeutlTheme.accent : BeutlTheme.textSecondary)
                    .frame(minWidth: 14, alignment: .trailing)
                Text(MarkdownBlock.inline(text))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(indent) * 16)
            .accessibilityElement(children: .combine)
            .accessibilityValue(isChecked ? "Done" : "Not done")
        case .quote(let text):
            Text(MarkdownBlock.inline(text))
                .foregroundStyle(BeutlTheme.textSecondary)
                .padding(.leading)
                .overlay(alignment: .leading) {
                    Capsule().fill(BeutlTheme.accent.opacity(0.6)).frame(width: 3)
                }
        case .code(_, let text):
            ScrollView(.horizontal, showsIndicators: false) {
                Text(text)
                    .font(.footnote.monospaced())
                    .foregroundStyle(BeutlTheme.textPrimary)
                    .padding()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(BeutlTheme.surface, in: .rect(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(BeutlTheme.border)
            }
        case .table(let header, let alignments, let rows):
            MarkdownTableView(header: header, alignments: alignments, rows: rows)
        case .rule:
            Rectangle().fill(BeutlTheme.strokeStrong).frame(height: 1)
        }
    }
}

/// A table as the desktop renders one: a bordered grid with a header row, aligned columns and wrapped cells.
/// Wide tables scroll sideways instead of squeezing their columns.
private struct MarkdownTableView: View {
    let header: [String]
    let alignments: [MarkdownBlock.TableAlignment]
    let rows: [[String]]

    private var columnCount: Int { header.count }

    private func columnWidth(_ column: Int) -> CGFloat {
        let lengths = ([header[column]] + rows.map { column < $0.count ? $0[column] : "" }).map(\.count)
        let longest = lengths.max() ?? 0
        return min(240, max(72, CGFloat(longest) * 8 + 24))
    }

    private func alignment(_ column: Int) -> Alignment {
        switch column < alignments.count ? alignments[column] : .leading {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }

    private func textAlignment(_ column: Int) -> TextAlignment {
        switch column < alignments.count ? alignments[column] : .leading {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }

    private func row(_ cells: [String], isHeader: Bool, widths: [CGFloat]) -> some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(0..<columnCount, id: \.self) { column in
                let text = column < cells.count ? cells[column] : ""
                Text(MarkdownBlock.inline(text))
                    .font(isHeader ? .subheadline.weight(.semibold) : .subheadline)
                    .foregroundStyle(BeutlTheme.textPrimary)
                    .multilineTextAlignment(textAlignment(column))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .frame(width: widths[column], alignment: alignment(column))
                    .overlay(alignment: .trailing) {
                        if column < columnCount - 1 {
                            Rectangle().fill(BeutlTheme.stroke).frame(width: 1)
                        }
                    }
            }
        }
        .background(isHeader ? Color.white.opacity(0.04) : Color.clear)
    }

    var body: some View {
        let widths = (0..<columnCount).map(columnWidth)
        ScrollView(.horizontal, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                row(header, isHeader: true, widths: widths)
                ForEach(Array(rows.enumerated()), id: \.offset) { _, cells in
                    Rectangle().fill(BeutlTheme.stroke).frame(height: 1)
                    row(cells, isHeader: false, widths: widths)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(BeutlTheme.strokeStrong, lineWidth: 1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
