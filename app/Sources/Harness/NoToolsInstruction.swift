import Foundation

/// Says whether the user's own words contain an explicit, unqualified "no tools" instruction.
/// A startup hint only: it must never remove a tool, or grant or refuse permission.
/// Pass `ChatMessage.text`, never an assembled prompt. Any doubt is `false`, the standard path.
///
/// 1. Marked data (code, quotes, tags, blockquotes) is skipped. Left open: doubt.
/// 2. The instruction must be a whole sentence from a closed list, and not a question.
/// 3. It must stand where people write, not where they paste.
/// 4. Any other mention of tools or of a connection, or a later change of mind, is doubt.
struct NoToolsInstruction {
    private static let instructions: Set<String> = [
        "no tools", "no tool calls", "no tool use", "dont use tools", "do not use tools",
        "dont use any tools", "do not use any tools", "dont run anything", "do not run anything",
    ]
    private static let mentions: Set<String> = ["tool", "tools", "browser", "connector", "connectors", "mcp"]
    private static let turns = ["actually", "but", "except", "unless", "however", "wait", "nevermind",
                                "never mind", "scratch that", "on second thought"]

    /// `connections` are the names already known for this chat, such as "claude.ai GitHub".
    static func found(in text: String, connections: some Sequence<String> = [String]()) -> Bool {
        var scan = NoToolsInstruction(names: mentions.union(connections.flatMap(words(of:))))
        return scan.run(Array(text.unicodeScalars))
    }

    private static func words(of connection: String) -> [String] {
        let name = connection.split(separator: ":").last.map(String.init) ?? connection
        return name.lowercased().split { !$0.isLetter }.map(String.init)
            .filter { $0.count > 2 && !["claude", "harness", "server"].contains($0) }
    }

    private let names: Set<String>
    private init(names: Set<String>) { self.names = names }

    // The sentence being read. Only its first words can matter.
    private var sentence: [String] = [], plain = true, word = "", mentioned = false
    // Where it stands.
    private var lines = 0, ownWords = true, pasted = false, afterColon = false
    private var colonEndsLine = false, colonAbove = false, closingOnly = false
    private var inBlock = false, closing = false
    // What was found.
    private var instructed = false, accepted = false, doubt = false

    private mutating func run(_ s: [Unicode.Scalar]) -> Bool {
        var i = 0, lineStart = true
        while i < s.count, !doubt {
            if lineStart {
                lineStart = false
                var j = i
                while j < s.count, Self.blank(s[j]) { j += 1 }
                if j == s.count { break }
                if Self.newline(s[j]) { endBlock(); i = j + 1; lineStart = true; continue }
                if s[j] == ">" {
                    while j < s.count, !Self.newline(s[j]) { j += 1 }
                    endMarked()
                    i = j + 1; lineStart = true
                    continue
                }
                i = j
                beginLine()
            }
            let c = s[i]
            if let end = Self.marked(s, i) {
                guard end > i else { return false }
                endWord()
                plain = false
                // Marked text with its own lines is a block, and settles what a colon introduced.
                if s[i..<end].contains(where: Self.newline) { endSentence(); endMarked(); inBlock = true }
                afterColon = false; colonEndsLine = false
                i = end
                continue
            }
            if Self.newline(c) {
                endSentence()
                if colonEndsLine { colonAbove = true; closingOnly = true }
                afterColon = false; colonEndsLine = false
                lineStart = true
            } else if Self.blank(c) {
                endWord()
            } else if Self.stop(c) {
                endWord()
                var j = i, question = false
                while j < s.count, Self.stop(s[j]) { question = question || s[j] == "?"; j += 1 }
                let ends = j == s.count || Self.blank(s[j]) || Self.newline(s[j])
                // "1. No tools" is a list item, not two sentences.
                if ends, !(sentence.count == 1 && sentence[0].allSatisfy(\.isNumber)) {
                    if question { plain = false }
                    endSentence()
                } else { plain = false }
                colonEndsLine = false
                i = j
                continue
            } else if c.properties.isAlphabetic || c.properties.numericType != nil {
                word.unicodeScalars.append(c)
                colonEndsLine = false
            } else if c != "'" && c != "\u{2019}" {
                endWord()
                colonEndsLine = c == ":"
                if c == "," { sentence.append(",") } else { plain = false }
                if c == ":", i + 1 == s.count || Self.blank(s[i + 1]) || Self.newline(s[i + 1]) { afterColon = true }
            }
            i += 1
        }
        endSentence()
        endBlock()
        return (accepted || closing) && !doubt
    }

    // MARK: Words and sentences

    private mutating func endWord() {
        guard !word.isEmpty else { return }
        let w = word.lowercased()
        word = ""
        if names.contains(w) || (w == "them" && ["use", "using"].contains(sentence.last)) { mentioned = true }
        if sentence.count < 12 { sentence.append(w) } else { sentence[11] = w }
    }

    private mutating func endSentence() {
        endWord()
        defer { sentence.removeAll(keepingCapacity: true); plain = true; mentioned = false }
        guard !sentence.isEmpty else { return }
        if plain, isInstruction {
            instructed = true
            guard !afterColon, !pasted else { return }
            if ownWords { accepted = true } else if lines == 1 { closing = true }
            return
        }
        let start = sentence.prefix(3).joined(separator: " ") + " "
        if mentioned || (instructed && Self.turns.contains { start.hasPrefix($0 + " ") }) { doubt = true }
    }

    private var isInstruction: Bool {
        guard sentence.count < 12 else { return false }
        var w = sentence[...]
        if w.first == "please" { w = w.dropFirst(); if w.first == "," { w = w.dropFirst() } }
        if w.last == "please" { w = w.dropLast(); if w.last == "," { w = w.dropLast() } }
        if w.suffix(2) == ["at", "all"] { w = w.dropLast(2) }
        return Self.instructions.contains(w.joined(separator: " "))
    }

    // MARK: Where the user writes

    private mutating func beginLine() {
        // Another line below: not the closing one after all, and not a one-line paragraph.
        closing = false
        inBlock = true
        lines += 1
        if colonAbove { colonAbove = false; pasted = true }
    }

    private mutating func endBlock() {
        guard inBlock else { return }
        // With nothing introduced by a colon, a one-line paragraph anywhere is the user's own.
        if closing, !closingOnly { accepted = true }
        inBlock = false
        lines = 0
        ownWords = false
        pasted = false
    }

    private mutating func endMarked() {
        endBlock()
        ownWords = true
        colonAbove = false
        closingOnly = false
        closing = false
    }

    // MARK: Characters

    private static func newline(_ c: Unicode.Scalar) -> Bool { c == "\n" || c == "\u{2028}" || c == "\u{2029}" }
    private static func blank(_ c: Unicode.Scalar) -> Bool { c == " " || c == "\t" || c == "\r" || c == "\u{A0}" }
    private static func stop(_ c: Unicode.Scalar) -> Bool { c == "." || c == "!" || c == "?" || c == "\u{2026}" }
    private static func inWord(_ s: [Unicode.Scalar], _ i: Int) -> Bool {
        s.indices.contains(i) && (s[i].properties.isAlphabetic || s[i].properties.numericType != nil)
    }

    /// Where the marked text opening at `i` ends. Nil when none opens there; `i` itself when it never closes.
    private static func marked(_ s: [Unicode.Scalar], _ i: Int) -> Int? {
        switch s[i] {
        case "`", "~":
            func run(_ from: Int) -> Int { var j = from; while j < s.count, s[j] == s[i] { j += 1 }; return j - from }
            let n = run(i)
            if s[i] == "~", n < 3 { return nil }
            var j = i + n
            while j < s.count {
                if s[j] == s[i] { let m = run(j); if m == n { return j + m }; j += m } else { j += 1 }
            }
            return i
        case "\"", "\u{201C}", "\u{201D}", "\u{201E}", "\u{AB}", "\u{BB}":
            let closers: [Unicode.Scalar] = s[i] == "\"" ? ["\""] : s[i] == "\u{AB}" ? ["\u{BB}"] : s[i] == "\u{BB}" ? ["\u{AB}"]
                : s[i] == "\u{201E}" ? ["\u{201C}", "\u{201D}"] : ["\u{201D}"]
            return s[(i + 1)...].firstIndex { closers.contains($0) }.map { $0 + 1 } ?? i
        case "'", "\u{2018}":
            // An opening quote mark, not an apostrophe.
            guard !inWord(s, i - 1), inWord(s, i + 1) else { return nil }
            return s.indices[(i + 1)...].first { (s[$0] == "'" || s[$0] == "\u{2019}") && !inWord(s, $0 + 1) }.map { $0 + 1 } ?? i
        case "<":
            guard !inWord(s, i - 1), i + 1 < s.count else { return nil }
            if s[i + 1] == "!" { return i }
            guard tag(s, i) != nil else { return nil }
            var depth = 0, j = i
            while j < s.count {
                guard s[j] == "<", let t = tag(s, j) else { j += 1; continue }
                depth += t.change
                j = t.end
                if depth <= 0 { return j }
            }
            return i
        default: return nil
        }
    }

    private static func tag(_ s: [Unicode.Scalar], _ i: Int) -> (end: Int, change: Int)? {
        var j = i + 1
        let closes = j < s.count && s[j] == "/"
        if closes { j += 1 }
        guard inWord(s, j) else { return nil }
        while inWord(s, j) || (j < s.count && (s[j] == "-" || s[j] == "_")) { j += 1 }
        guard j < s.count, s[j] == ">" || s[j] == "/" || blank(s[j]) else { return nil }
        while j < s.count, s[j] != ">" {
            if s[j] == "<" || newline(s[j]) { return nil }
            j += 1
        }
        guard j < s.count else { return nil }
        return (j + 1, closes ? -1 : s[j - 1] == "/" ? 0 : 1)
    }
}
