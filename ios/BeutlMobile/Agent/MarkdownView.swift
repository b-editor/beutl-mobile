import SwiftUI

/// The blocks of a Markdown message: paragraphs, headings, lists, quotes and fenced code.
///
/// Inline syntax (emphasis, code, links) is left to `AttributedString`; this splits the blocks that `Text` cannot lay
/// out, which is all an agent's messages use. Anything it does not recognise stays a paragraph.
enum MarkdownBlock: Equatable, Sendable {
    case paragraph(String)
    case heading(level: Int, text: String)
    case listItem(marker: String, text: String, indent: Int)
    case quote(String)
    case code(language: String?, text: String)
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
        for rawLine in normalized.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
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
                continue
            }
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                flush()
                let fence = String(trimmed.prefix { $0 == trimmed.first })
                let language = trimmed.dropFirst(fence.count).trimmingCharacters(in: .whitespaces)
                code = (language.isEmpty ? nil : language, fence, [])
                continue
            }
            if trimmed.isEmpty {
                flush()
                continue
            }
            if let match = trimmed.wholeMatch(of: /(#{1,6})\s+(.+?)\s*#*/) {
                flush()
                blocks.append(.heading(level: match.1.count, text: String(match.2)))
                continue
            }
            if trimmed.wholeMatch(of: /([-*_])(\s*\1){2,}/) != nil {
                flush()
                blocks.append(.rule)
                continue
            }
            let indent = line.prefix { $0 == " " }.count / 2
            if let match = trimmed.wholeMatch(of: /([-*+]|\d{1,3}[.)])\s+(.*)/) {
                flush()
                let marker = String(match.1)
                blocks.append(.listItem(
                    marker: marker.first?.isNumber == true ? marker : "•", text: String(match.2), indent: indent))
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
                continue
            }
            // A line after a list item, indented, continues it.
            if paragraph.isEmpty, indent > 0, case .listItem(let marker, let text, let level)? = blocks.last {
                blocks[blocks.count - 1] = .listItem(marker: marker, text: text + "\n" + trimmed, indent: level)
                continue
            }
            paragraph.append(trimmed)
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
        // The agent writes these: keep only web and mail links, so a tap never opens another app's scheme.
        for run in string.runs {
            if let url = run.link, !["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") {
                string[run.range].link = nil
            }
        }
        return string
    }
}

/// A Markdown message laid out block by block.
struct MarkdownView: View {
    let blocks: [MarkdownBlock]

    init(_ markdown: String) {
        blocks = MarkdownBlock.parse(markdown)
    }

    var body: some View {
        VStack(alignment: .leading) {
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
        case .quote(let text):
            Text(MarkdownBlock.inline(text))
                .foregroundStyle(BeutlTheme.textSecondary)
                .padding(.leading)
                .overlay(alignment: .leading) {
                    Rectangle().fill(BeutlTheme.strokeStrong).frame(width: 3)
                }
        case .code(_, let text):
            ScrollView(.horizontal, showsIndicators: false) {
                Text(text)
                    .font(.footnote.monospaced())
                    .foregroundStyle(BeutlTheme.textPrimary)
                    .padding()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.fill.quaternary, in: .rect(cornerRadius: 10, style: .continuous))
        case .rule:
            Rectangle().fill(BeutlTheme.strokeStrong).frame(height: 1)
        }
    }
}
