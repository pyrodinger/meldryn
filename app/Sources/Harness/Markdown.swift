import AppKit
import Charts
import SwiftUI

// MARK: - Blocks

/// A reply, split into the blocks the chat draws differently.
enum MDBlock: Equatable {
    case heading(level: Int, text: String)
    case paragraph(String)
    case list([MDItem])
    case quote(String)
    case code(lang: String, text: String)
    case table(MDTable)
    case chart(ChartSpec)
    case schedule(ScheduleSpec)
    case image(path: String, alt: String)
    case math(String)          // $$…$$, \[…\] or a ```math block
    case diagram(String)       // a ```mermaid block
    case rule
}

struct MDItem: Equatable {
    var level: Int
    var marker: String   // "•", "◦" or "1."
    var text: String
}

struct MDTable: Equatable {
    enum Align: Equatable { case leading, center, trailing }
    var header: [String]
    var rows: [[String]]
    var align: [Align]

    /// Tab-separated, so it pastes straight into a spreadsheet.
    var tsv: String { ([header] + rows).map { $0.joined(separator: "\t") }.joined(separator: "\n") }
}

/// The JSON a reply puts in a ```chart block.
struct ChartSpec: Codable, Equatable {
    struct Series: Codable, Equatable { var name: String; var values: [Double?] }
    var type: String?
    var title: String?
    var unit: String?
    var x: [String]
    var series: [Series]

    var table: MDTable {
        MDTable(header: [""] + series.map(\.name),
                rows: x.indices.map { i in [x[i]] + series.map { s in i < s.values.count ? s.values[i].map(Self.format) ?? "" : "" } },
                align: [.leading] + series.map { _ in .trailing })
    }

    /// Reads the chart JSON leniently. Models drift from the asked-for shape (labels, datasets, {x, y} points,
    /// Chart.js style), so take whatever clearly means "these labels, these numbers".
    static func read(_ json: String) -> ChartSpec? {
        guard let o = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] else { return nil }
        func num(_ v: Any?) -> Double? {
            if let n = v as? NSNumber { return n.doubleValue }
            if let s = v as? String { return Double(s.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: CharacterSet(charactersIn: "$€£%  "))) }
            if let d = v as? [String: Any] { return num(d["y"] ?? d["value"] ?? d["v"]) }
            return nil
        }
        func label(_ v: Any?) -> String? {
            if let s = v as? String { return s }
            if let n = v as? NSNumber { return n.stringValue }
            if let d = v as? [String: Any] { return label(d["x"] ?? d["label"] ?? d["name"] ?? d["category"]) }
            return nil
        }
        func axisText(_ v: Any?) -> String? { (v as? String) ?? ((v as? [String: Any])?["label"] as? String) ?? ((v as? [String: Any])?["title"] as? String) }
        let data = o["data"] as? [String: Any]
        var x: [String] = ((o["x"] ?? o["labels"] ?? o["categories"] ?? o["xLabels"] ?? o["xValues"] ?? data?["labels"]
            ?? (o["xAxis"] as? [String: Any]).flatMap { $0["values"] ?? $0["categories"] ?? $0["data"] ?? $0["labels"] }) as? [Any] ?? [])
            .compactMap(label)
        var series: [Series] = []
        let raw = (o["series"] ?? o["datasets"] ?? data?["datasets"]) as? [Any]
        for (i, s) in (raw ?? []).enumerated() {
            guard let d = s as? [String: Any] else { continue }
            let points = (d["values"] ?? d["data"] ?? d["y"] ?? d["points"]) as? [Any] ?? []
            if x.isEmpty, points.first is [String: Any] { x = points.compactMap(label) }
            series.append(Series(name: (d["name"] ?? d["label"]) as? String ?? "Series \(i + 1)", values: points.map(num)))
        }
        if series.isEmpty, let points = (o["values"] ?? o["data"] ?? o["points"] ?? o["y"]) as? [Any], !points.isEmpty {
            if x.isEmpty, points.first is [String: Any] { x = points.compactMap(label) }
            series = [Series(name: (o["seriesName"] as? String) ?? axisText(o["yAxis"]) ?? "Value", values: points.map(num))]
        }
        guard let longest = series.map(\.values.count).max(), longest > 0, series.contains(where: { $0.values.contains { $0 != nil } }) else { return nil }
        if x.isEmpty { x = (1...longest).map(String.init) }
        var type = (o["type"] ?? o["kind"] ?? o["chartType"]) as? String ?? "bar"
        type = ["line", "area"].contains(type) ? type : (type == "scatter" || type == "spline" ? "line" : "bar")
        return ChartSpec(type: type, title: o["title"] as? String,
                         unit: (o["unit"] as? String) ?? axisText(o["yAxis"]) ?? (o["yLabel"] as? String),
                         x: x, series: Array(series.prefix(4)))
    }

    static func format(_ v: Double) -> String {
        v.rounded() == v ? String(Int(v)) : String(format: "%.2f", v)
    }
}

enum Markdown {
    private static var cache: [String: [MDBlock]] = [:]

    /// `cache: false` for text still streaming in: its many half-written versions would push
    /// finished messages out of the cache.
    static func blocks(_ text: String, cache useCache: Bool = true) -> [MDBlock] {
        if let hit = cache[text] { return hit }
        let out = parse(text)
        guard useCache else { return out }
        if cache.count > 400 { cache.removeAll() }
        cache[text] = out
        return out
    }

    private static let listItem = try! NSRegularExpression(pattern: #"^(\s*)([-*+]|\d{1,3}[.)])\s+(.*)$"#)
    private static let tableRule = try! NSRegularExpression(pattern: #"^\s*\|?\s*:?-{2,}:?\s*(\|\s*:?-{2,}:?\s*)*\|?\s*$"#)
    private static let imageLine = try! NSRegularExpression(pattern: #"^!\[([^\]]*)\]\(\s*(?:<([^>]+)>|([/~][^)]*?|[^)\s]+))(?:\s+"[^"]*")?\s*\)$"#)

    static func parse(_ text: String) -> [MDBlock] {
        let lines = text.components(separatedBy: "\n")
        var blocks: [MDBlock] = []
        var para: [String] = []
        var i = 0

        func flush() {
            let p = para.joined(separator: "\n").trimmingCharacters(in: .whitespaces)
            if !p.isEmpty { blocks.append(.paragraph(p)) }
            para = []
        }
        func match(_ re: NSRegularExpression, _ s: String) -> [String]? {
            guard let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
            return (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } ?? "" }
        }

        while i < lines.count {
            let line = lines[i]
            let t = line.trimmingCharacters(in: .whitespaces)

            if t.hasPrefix("```") {
                flush()
                let lang = String(t.dropFirst(3)).trimmingCharacters(in: .whitespaces).lowercased()
                var body: [String] = []
                i += 1
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") { body.append(lines[i]); i += 1 }
                i += 1
                let code = body.joined(separator: "\n")
                if lang == "schedule", let spec = ScheduleSpec.read(code) {
                    blocks.append(.schedule(spec))
                } else if lang == "chart", let spec = ChartSpec.read(code) {
                    blocks.append(.chart(spec))
                } else if lang == "mermaid" {
                    blocks.append(.diagram(code))
                } else if ["math", "latex", "tex", "katex"].contains(lang) {
                    blocks.append(.math(code.trimmingCharacters(in: .whitespacesAndNewlines)))
                } else {
                    blocks.append(.code(lang: lang, text: code))
                }
                continue
            }
            // Display math: $$ … $$ or \[ … \], on one line or several.
            if t.hasPrefix("$$") || t.hasPrefix("\\[") {
                let close = t.hasPrefix("$$") ? "$$" : "\\]"
                var body = String(t.dropFirst(2))
                if body.hasSuffix(close), body.count >= 2 {
                    body.removeLast(2)
                    flush(); blocks.append(.math(body.trimmingCharacters(in: .whitespaces))); i += 1; continue
                }
                var j = i + 1, lines2 = [body]
                while j < lines.count, !lines[j].trimmingCharacters(in: .whitespaces).hasSuffix(close) { lines2.append(lines[j]); j += 1 }
                if j < lines.count {
                    let end = lines[j].trimmingCharacters(in: .whitespaces)
                    lines2.append(String(end.dropLast(2)))
                    flush(); blocks.append(.math(lines2.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines))); i = j + 1; continue
                }
            }
            if t.isEmpty { flush(); i += 1; continue }
            if let hashes = t.firstIndex(where: { $0 != "#" }), hashes != t.startIndex, t[hashes] == " ",
               t.distance(from: t.startIndex, to: hashes) <= 6 {
                flush()
                blocks.append(.heading(level: t.distance(from: t.startIndex, to: hashes), text: String(t[hashes...]).trimmingCharacters(in: .whitespaces)))
                i += 1; continue
            }
            if t.count >= 3, Set(t.replacingOccurrences(of: " ", with: "")).count == 1, let c = t.first, "-*_".contains(c) {
                flush(); blocks.append(.rule); i += 1; continue
            }
            if t.hasPrefix(">") {
                flush()
                var q: [String] = []
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(">") {
                    q.append(String(lines[i].trimmingCharacters(in: .whitespaces).dropFirst()).trimmingCharacters(in: .whitespaces)); i += 1
                }
                blocks.append(.quote(q.joined(separator: "\n"))); continue
            }
            if t.contains("|"), i + 1 < lines.count, match(tableRule, lines[i + 1]) != nil {
                flush()
                let cells = { (s: String) -> [String] in
                    var s = s.trimmingCharacters(in: .whitespaces)
                    if s.hasPrefix("|") { s.removeFirst() }
                    if s.hasSuffix("|") { s.removeLast() }
                    return s.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
                }
                let header = cells(line)
                let rules = cells(lines[i + 1])
                i += 2
                var rows: [[String]] = []
                while i < lines.count, lines[i].contains("|"), !lines[i].trimmingCharacters(in: .whitespaces).isEmpty {
                    var r = cells(lines[i])
                    r = Array(r.prefix(header.count)) + Array(repeating: "", count: max(0, header.count - r.count))
                    rows.append(r); i += 1
                }
                var align: [MDTable.Align] = header.indices.map { c in
                    let rule = c < rules.count ? rules[c] : ""
                    if rule.hasPrefix(":") && rule.hasSuffix(":") { return .center }
                    if rule.hasSuffix(":") { return .trailing }
                    return .leading
                }
                // Numbers line up on the right, whatever the model wrote.
                for c in header.indices where align[c] == .leading {
                    let filled = rows.map { $0[c] }.filter { !$0.isEmpty }
                    if !filled.isEmpty, filled.filter(isNumber).count * 2 >= filled.count + 1 { align[c] = .trailing }
                }
                blocks.append(.table(MDTable(header: header, rows: rows, align: align))); continue
            }
            if match(listItem, line) != nil {
                flush()
                var items: [MDItem] = []
                while i < lines.count {
                    let l = lines[i]
                    if let m = match(listItem, l) {
                        let level = min(3, m[1].replacingOccurrences(of: "\t", with: "    ").count / 2)
                        let ordered = m[2].first?.isNumber == true
                        let marker = ordered ? m[2].replacingOccurrences(of: ")", with: ".") : (level == 0 ? "•" : "◦")
                        items.append(MDItem(level: level, marker: marker, text: m[3])); i += 1
                    } else if !l.trimmingCharacters(in: .whitespaces).isEmpty, l.hasPrefix("  "), !items.isEmpty {
                        items[items.count - 1].text += "\n" + l.trimmingCharacters(in: .whitespaces); i += 1
                    } else { break }
                }
                blocks.append(.list(items)); continue
            }
            if let m = match(imageLine, t) {
                flush(); blocks.append(.image(path: m[2].isEmpty ? m[3] : m[2], alt: m[1])); i += 1; continue
            }
            para.append(line)
            i += 1
        }
        flush()
        return blocks
    }

    static func isNumber(_ s: String) -> Bool {
        let core = s.replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespaces)
        guard !core.isEmpty else { return false }
        let stripped = core.trimmingCharacters(in: CharacterSet(charactersIn: "$€£¥₵+-−~≈%xX×kKMB "))
        return !stripped.isEmpty && stripped.allSatisfy { $0.isNumber || $0 == "." || $0 == "," || $0 == "–" || $0 == "-" || $0 == " " }
            && stripped.first?.isNumber == true
    }

    // MARK: Inline

    private static var inlineCache: [String: AttributedString] = [:]

    /// Bold, italics, links and `code`, in our type: Geist, with code in mono on a soft pill.
    static func inline(_ s: String, size: CGFloat = 14, cache useCache: Bool = true) -> AttributedString {
        let key = "\(size)|" + s
        if let hit = inlineCache[key] { return hit }
        let a = style(s, size: size)
        guard useCache else { return a }
        if inlineCache.count > 2000 { inlineCache.removeAll() }
        inlineCache[key] = a
        return a
    }

    private static func style(_ s: String, size: CGFloat) -> AttributedString {
        var a = (try? AttributedString(markdown: PathLink.spaced(s), options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
        PathLink.mark(&a)
        PathLink.adopt(&a)
        for run in a.runs {
            let r = run.range
            if let intent = run.inlinePresentationIntent {
                if intent.contains(.code) {
                    a[r].font = Font.custom("Geist Mono", size: size - 2)
                    a[r].backgroundColor = Palette.codeTint
                } else if intent.contains(.stronglyEmphasized) {
                    a[r].font = Font.custom("Geist", size: size).weight(.semibold)
                } else if intent.contains(.emphasized) {
                    a[r].font = Font.custom("Geist", size: size).italic()
                }
                if intent.contains(.strikethrough) { a[r].strikethroughStyle = .single }
            }
            if run.link != nil {
                a[r].foregroundColor = Palette.link
                // A file name reads as a link, not as code on a pill.
                if run.link?.scheme == PathLink.scheme {
                    a[r].font = Font.custom("Geist", size: size)
                    a[r].backgroundColor = nil
                }
            }
        }
        return a
    }
}

// MARK: - The reply

/// A whole reply, block by block.
/// A reply as it streams: the finished paragraphs are drawn once and left alone; only the one
/// still being written is read and drawn again as words arrive.
struct StreamingMarkdown: View {
    let text: String

    var body: some View {
        let (done, tail) = Self.split(text)
        VStack(alignment: .leading, spacing: 10) {
            if !done.isEmpty { MarkdownView(text: done).equatable() }
            if !tail.isEmpty { MarkdownView(text: tail, live: true) }
        }
    }

    /// Splits at the last blank line outside a code block, chart or table.
    static func split(_ t: String) -> (String, String) {
        var fence = false, cut: String.Index?
        var i = t.startIndex
        var lineStart = i
        while i < t.endIndex {
            if t[i] == "\n" {
                let line = t[lineStart..<i]
                if line.hasPrefix("```") { fence.toggle() }
                let next = t.index(after: i)
                if !fence, next < t.endIndex, t[next] == "\n" { cut = next }
                lineStart = next
            }
            i = t.index(after: i)
        }
        guard let cut else { return ("", t) }
        let done = String(t[..<cut]).trimmingCharacters(in: .whitespacesAndNewlines)
        let tail = String(t[cut...]).trimmingCharacters(in: .newlines)
        return (done, tail)
    }
}

struct MarkdownView: View, Equatable {
    let text: String
    var live = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(Markdown.blocks(text, cache: !live).enumerated()), id: \.offset) { i, block in
                BlockView(block: block, first: i == 0, live: live)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct BlockView: View {
    let block: MDBlock
    let first: Bool
    var live = false

    private func inl(_ s: String, size: CGFloat = 14) -> AttributedString { Markdown.inline(s, size: size * ReadingPreferences.scale, cache: !live) }

    var body: some View {
        switch block {
        case let .heading(level, text):
            Text(inl(text, size: level == 1 ? 16 : 14))
                .font(Font.custom("Geist", size: (level == 1 ? 16 : 14) * ReadingPreferences.scale).weight(.semibold)).foregroundStyle(Palette.text)
                .lineHeight(level == 1 ? 16 : 14, level == 1 ? 24 : 22)
                .textSelection(.enabled)
                .padding(.top, first ? 0 : 4)
        case let .paragraph(text) where !live && MathText.hasMath(text):
            MathText(text: text, styled: { inl($0) }).font(Fonts.reading).foregroundStyle(Palette.reading).lineHeight(14, 22)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        case let .math(src):
            if live { Text(src).font(Fonts.mono).foregroundStyle(Palette.text2) } else { MathBlock(src: src) }
        case let .diagram(src):
            DiagramBlock(src: src, live: live)
        case let .paragraph(text):
            Text(inl(text)).font(Fonts.reading).foregroundStyle(Palette.reading).lineHeight(14, 22)
                .textSelection(.enabled)
                .tagged(inl(text))
                .fixedSize(horizontal: false, vertical: true)
        case let .list(items):
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(item.marker).font(Fonts.reading).foregroundStyle(item.level == 0 ? Palette.text2 : Palette.text3)
                            .frame(minWidth: 12, alignment: .center)
                        Text(inl(item.text)).font(Fonts.reading).foregroundStyle(Palette.reading).lineHeight(14, 22)
                            .textSelection(.enabled)
                            .tagged(inl(item.text))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.leading, CGFloat(item.level) * 24 + 4)
                }
            }
        case let .quote(text):
            HStack(alignment: .top, spacing: 12) {
                RoundedRectangle(cornerRadius: 2).fill(Palette.borderStrong).frame(width: 3)
                Text(inl(text)).font(Fonts.reading).foregroundStyle(Palette.text2).lineHeight(14, 22)
                    .textSelection(.enabled)
                    .tagged(inl(text))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .fixedSize(horizontal: false, vertical: true)
        case let .code(lang, text):
            CodeBlock(lang: lang, code: text)
        case let .table(table):
            TableBlock(table: table)
        case let .chart(spec):
            ChartBlock(spec: spec)
        case let .schedule(spec):
            ScheduleCard(spec: spec)
        case let .image(path, alt):
            ImageBlock(path: path, alt: alt)
        case .rule:
            Rectangle().fill(Palette.border).frame(height: 1).padding(.vertical, 4)
        }
    }
}

// MARK: - Small shared pieces

/// A quiet text button with an icon: Copy, Show all, Open.
struct QuietButton: View {
    let icon: String?
    let label: String
    var color: Color = Palette.text2
    let action: () -> Void
    @StateObject private var hover = Box(false)

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let icon { Image(systemName: icon).font(.system(size: 10, weight: .semibold)) }
                Text(label).font(Fonts.small)
            }
            .foregroundStyle(color)
            .padding(.horizontal, 8).frame(height: 24)
            .background(hover.value ? Palette.surface2 : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover.value = $0 }
    }
}

/// Copy, then say "Copied" for a moment.
struct CopyButton: View {
    var label = "Copy"
    let text: () -> String
    @StateObject private var done = Box(false)

    var body: some View {
        QuietButton(icon: done.value ? "checkmark" : "doc.on.doc", label: done.value ? "Copied" : label) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text(), forType: .string)
            done.value = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { done.value = false }
        }
    }
}

/// Copy as a small icon, then a check for a moment.
struct CopyIcon: View {
    let text: () -> String
    @StateObject private var done = Box(false)
    @StateObject private var hover = Box(false)

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text(), forType: .string)
            done.value = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { done.value = false }
        } label: {
            Image(systemName: done.value ? "checkmark" : "doc.on.doc").font(.system(size: 11))
                .foregroundStyle(hover.value || done.value ? Palette.text : Palette.text3)
                .frame(width: 24, height: 24)
                .background(hover.value ? Palette.surface2 : .clear, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover.value = $0 }
        .help(done.value ? "Copied" : "Copy")
    }
}

// MARK: - Code

private struct CodeBlock: View {
    let lang: String
    let code: String
    @StateObject private var expanded = Box(false)
    private static let foldAt = 24

    var body: some View {
        let lines = code.components(separatedBy: "\n")
        let folded = lines.count > Self.foldAt && !expanded.value
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(lang.isEmpty ? "code" : lang).font(Fonts.small).foregroundStyle(Palette.text3)
                if lines.count > Self.foldAt { Text("· \(lines.count) lines").font(Fonts.small).foregroundStyle(Palette.text3) }
                Spacer()
                CopyIcon { code }
            }
            .padding(.leading, 12).padding(.trailing, 4).frame(height: 28)
            Text(Highlighter.highlight(folded ? lines.prefix(Self.foldAt).joined(separator: "\n") : code, lang: lang))
                .font(Fonts.codeBlock).lineSpacing(20 - 13 * 1.2)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12).padding(.top, 2).padding(.bottom, 12)
            if lines.count > Self.foldAt {
                Button { expanded.value.toggle() } label: {
                    Text(expanded.value ? "Show less" : "Show all \(lines.count) lines").font(Fonts.smallStrong).foregroundStyle(Palette.accent)
                        .frame(maxWidth: .infinity).frame(height: 32)
                        .background(Palette.surface2)
                }
                .buttonStyle(.plain)
            }
        }
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.border))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

/// Just enough colour to read code: keywords, strings, numbers, comments, and names being called.
enum Highlighter {
    private static var cache: [String: AttributedString] = [:]
    private static let hashComments: Set<String> = ["python", "py", "sh", "bash", "zsh", "shell", "ruby", "rb", "yaml", "yml", "toml", "r", "perl", "make", "dockerfile", "ini", "conf"]
    private static let keywords: Set<String> = [
        "func", "let", "var", "if", "else", "for", "while", "return", "import", "from", "def", "class", "struct", "enum", "case",
        "switch", "break", "continue", "in", "of", "const", "function", "async", "await", "try", "catch", "throw", "throws", "raise",
        "new", "public", "private", "static", "final", "extension", "protocol", "guard", "do", "with", "as", "is", "not", "and", "or",
        "true", "false", "nil", "null", "None", "True", "False", "self", "this", "export", "default", "type", "interface", "lambda",
        "pass", "yield", "fn", "pub", "mut", "impl", "use", "mod", "match", "where", "go", "package", "defer", "select", "SELECT",
        "FROM", "WHERE", "JOIN", "ON", "GROUP", "BY", "ORDER", "INSERT", "UPDATE", "DELETE", "AND", "OR", "AS", "LIMIT", "elif", "then", "fi", "echo",
    ]

    static func highlight(_ code: String, lang: String) -> AttributedString {
        let key = lang + "\u{0}" + code
        if let hit = cache[key] { return hit }
        var a = AttributedString(code)
        a.foregroundColor = Palette.text
        let comment = hashComments.contains(lang) ? #"#.*"# : (lang == "sql" || lang == "lua" ? #"--.*"# : #"//.*"#)
        let pattern = "(\(comment))|(\"(?:\\\\.|[^\"\\\\\\n])*\"|'(?:\\\\.|[^'\\\\\\n])*'|`[^`]*`)|(\\b\\d+(?:\\.\\d+)?\\b)|(\\b[A-Za-z_][A-Za-z0-9_]*\\b)(\\s*\\()?"
        guard let re = try? NSRegularExpression(pattern: pattern) else { return a }
        let ns = code as NSString
        for m in re.matches(in: code, range: NSRange(location: 0, length: ns.length)) {
            let color: Color?
            var range = m.range
            if m.range(at: 1).location != NSNotFound { color = Palette.text3 }
            else if m.range(at: 2).location != NSNotFound { color = Palette.green }
            else if m.range(at: 3).location != NSNotFound { color = Palette.amber }
            else {
                range = m.range(at: 4)
                let word = ns.substring(with: range)
                if keywords.contains(word) { color = Palette.accent }
                else if m.range(at: 5).location != NSNotFound || word.first?.isUppercase == true { color = Palette.purple }
                else { color = nil }
            }
            guard let color, let r = Range(range, in: code), let ar = Range(r, in: a) else { continue }
            a[ar].foregroundColor = color
        }
        if cache.count > 300 { cache.removeAll() }
        cache[key] = a
        return a
    }
}

// MARK: - Tables

struct TableBlock: View {
    let table: MDTable
    var copyable = true

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                grid
                ScrollView(.horizontal) { grid.fixedSize() }.scrollIndicators(.hidden)
            }
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.border))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            if copyable { CopyButton(label: "Copy table") { table.tsv } }
        }
    }

    private var grid: some View {
        Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow {
                ForEach(table.header.indices, id: \.self) { c in
                    cell(table.header[c], c, style: Font.custom("Geist", size: 12 * ReadingPreferences.scale).weight(.medium), size: 12, color: Palette.text2).background(Palette.surface)
                }
            }
            ForEach(table.rows.indices, id: \.self) { r in
                Rectangle().fill(Palette.border).frame(height: 1).gridCellUnsizedAxes(.horizontal)
                let total = r == table.rows.count - 1 && table.rows.count > 2 &&
                    (table.rows[r].first?.lowercased().replacingOccurrences(of: "*", with: "").hasPrefix("total") ?? false)
                GridRow {
                    ForEach(table.header.indices, id: \.self) { c in
                        cell(table.rows[r][c], c, style: total ? Fonts.reading.weight(.medium) : Fonts.reading, size: 14, color: Palette.text)
                    }
                }
            }
        }
    }

    private func cell(_ s: String, _ c: Int, style: Font, size: CGFloat, color: Color) -> some View {
        let align = c < table.align.count ? table.align[c] : .leading
        let frame: Alignment = align == .trailing ? .trailing : align == .center ? .center : .leading
        return Text(Markdown.inline(s, size: size * ReadingPreferences.scale)).font(style).foregroundStyle(color)
            .monospacedDigit()
            .multilineTextAlignment(align == .trailing ? .trailing : align == .center ? .center : .leading)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 36, alignment: frame)
    }
}

// MARK: - Charts

/// A chart the reply asked for: title and unit, Chart or Table, Copy, and exact values on hover.
private struct ChartBlock: View {
    let spec: ChartSpec
    @StateObject private var asTable = Box(false)
    @StateObject private var selected = Box<String?>(nil)
    static let colors: [Color] = [Palette.accent, Palette.green, Palette.amber, Palette.purple]

    private struct Point: Identifiable {
        let id: String
        let x: String
        let series: String
        let value: Double
    }

    private var points: [Point] {
        spec.series.flatMap { s in
            spec.x.indices.compactMap { i in
                guard i < s.values.count, let v = s.values[i] else { return nil }
                return Point(id: s.name + "|" + spec.x[i], x: spec.x[i], series: s.name, value: v)
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 0) {
                    if let t = spec.title { Text(t).font(Fonts.bodyStrong).foregroundStyle(Palette.text) }
                    if let u = spec.unit { Text(u).font(Fonts.small).foregroundStyle(Palette.text2) }
                }
                Spacer()
                HStack(spacing: 0) {
                    toggle("chart.bar.xaxis", "Chart", on: !asTable.value) { asTable.value = false }
                    toggle("tablecells", "Table", on: asTable.value) { asTable.value = true }
                }
                .padding(2)
                .background(Palette.surface2, in: RoundedRectangle(cornerRadius: 8))
                CopyButton(label: "Copy data") { spec.table.tsv }
            }
            if asTable.value {
                TableBlock(table: spec.table, copyable: false)
            } else {
                if spec.series.count > 1 {
                    HStack(spacing: 16) {
                        ForEach(Array(spec.series.prefix(4).enumerated()), id: \.offset) { i, s in
                            HStack(spacing: 8) {
                                RoundedRectangle(cornerRadius: 2).fill(Self.colors[i]).frame(width: 8, height: 8)
                                Text(s.name).font(Fonts.small).foregroundStyle(Palette.text2)
                            }
                        }
                    }
                }
                chart.frame(height: 220)
            }
        }
        .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 16)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.border))
    }

    private var chart: some View {
        let kind = spec.type ?? "bar"
        let names = spec.series.prefix(4).map(\.name)
        return Chart {
            ForEach(points) { p in
                switch kind {
                case "line":
                    LineMark(x: .value("x", p.x), y: .value("value", p.value))
                        .foregroundStyle(by: .value("Series", p.series))
                        .interpolationMethod(.monotone)
                        .symbol(by: .value("Series", p.series))
                case "area":
                    AreaMark(x: .value("x", p.x), y: .value("value", p.value))
                        .foregroundStyle(by: .value("Series", p.series))
                        .opacity(0.5)
                default:
                    BarMark(x: .value("x", p.x), y: .value("value", p.value))
                        .foregroundStyle(by: .value("Series", p.series))
                        .position(by: .value("Series", p.series))
                        .cornerRadius(4)
                }
            }
            if let sel = selected.value {
                RuleMark(x: .value("x", sel))
                    .foregroundStyle(Palette.border)
                    .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                        tooltip(for: sel)
                    }
            }
        }
        .chartForegroundStyleScale(domain: names, range: Array(Self.colors.prefix(names.count)))
        .chartLegend(.hidden)
        .chartXSelection(value: Binding(get: { selected.value }, set: { selected.value = $0 }))
        .chartYAxis {
            AxisMarks(position: .leading) { _ in
                AxisGridLine().foregroundStyle(Palette.border)
                AxisValueLabel().font(Fonts.small).foregroundStyle(Palette.text3)
            }
        }
        .chartXAxis {
            // Long labels that would collide drop out instead of running together.
            AxisMarks { _ in AxisValueLabel(collisionResolution: .greedy(minimumSpacing: 8)).font(Fonts.small).foregroundStyle(Palette.text2) }
        }
    }

    private func tooltip(for x: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(x).font(Fonts.smallStrong).foregroundStyle(Palette.text)
            ForEach(Array(spec.series.prefix(4).enumerated()), id: \.offset) { i, s in
                if let idx = spec.x.firstIndex(of: x), idx < s.values.count, let v = s.values[idx] {
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 2).fill(Self.colors[i]).frame(width: 8, height: 8)
                        Text(s.name).font(Fonts.small).foregroundStyle(Palette.text2)
                        Text(ChartSpec.format(v)).font(Fonts.smallStrong).foregroundStyle(Palette.text).monospacedDigit()
                    }
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Palette.bg, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.border))
    }

    private func toggle(_ icon: String, _ label: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon).font(.system(size: 10, weight: .semibold))
                Text(label).font(Fonts.small)
            }
            .foregroundStyle(on ? Palette.text : Palette.text2)
            .padding(.horizontal, 8).frame(height: 24)
            .background(on ? Palette.bg : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Images

/// A picture on this Mac, in the reply or attached by you. Hover for Open, Copy and Show in Finder.
struct ImageBlock: View {
    let path: String
    var alt = ""
    var maxWidth: CGFloat = 680    // the width of the chat, so a screen's text can be read in place
    @StateObject private var hover = Box(false)

    /// Sized from its real pixels, two to a point so it's sharp on a Retina screen. The size written in the file
    /// can't be trusted: Figma's says 25 dots per inch, which blew pictures up to nearly three times their size.
    static func shown(_ image: NSImage, upTo most: CGFloat) -> CGSize {
        let px = image.representations.map { CGSize(width: $0.pixelsWide, height: $0.pixelsHigh) }.max { $0.width < $1.width } ?? .zero
        guard px.width > 0, px.height > 0 else {   // a drawing (SVG, PDF) has no pixels and stays sharp at any size
            let w = min(most, image.size.width); return CGSize(width: w, height: w * image.size.height / max(1, image.size.width))
        }
        let w = min(most, max(px.width / 2, min(px.width, 390)))
        return CGSize(width: w, height: w * px.height / px.width)
    }

    private var url: URL? {
        if path.hasPrefix("file://") { return URL(string: path) }
        if path.hasPrefix("/") || path.hasPrefix("~") { return URL(fileURLWithPath: PathLink.real(path)) }
        return nil
    }

    var body: some View {
        if let url, let image = NSImage(contentsOf: url) {
            let size = Self.shown(image, upTo: maxWidth)
            // A whole phone page is a long thin strip: show the top, and all of it when you click.
            let cut = size.height > 900 && size.height > size.width * 2.5
            Image(nsImage: image).resizable().interpolation(.high)
                .frame(width: size.width, height: size.height)
                .frame(height: cut ? 720 : size.height, alignment: .top).clipped()
                .overlay(alignment: .bottom) {
                    if cut {
                        Text("Click for the whole page").font(Fonts.smallStrong).foregroundStyle(Palette.text)
                            .padding(.horizontal, 12).frame(height: 28).background(Palette.bg, in: RoundedRectangle(cornerRadius: 8)).padding(12)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.border))
                .overlay(alignment: .topTrailing) {
                    if hover.value {
                        HStack(spacing: 0) {
                            icon("arrow.up.left.and.arrow.down.right", "Open") { PictureViewer.show(url) }
                            icon("doc.on.doc", "Copy") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.writeObjects([image])
                            }
                            icon("folder", "Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                        }
                        .padding(4)
                        .background(Palette.bg, in: RoundedRectangle(cornerRadius: 8))
                        .padding(8)
                    }
                }
                .onHover { hover.value = $0 }
                .onTapGesture { PictureViewer.show(url) }
                .help(alt)
        } else {
            // Said plainly, so a missing picture doesn't read as part of the reply.
            Text("Couldn’t show this picture: \(alt.isEmpty ? path : alt)").font(Fonts.small).foregroundStyle(Palette.text2).help(path)
        }
    }

    private func icon(_ name: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.text)
                .frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help)
    }
}
