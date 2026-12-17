import AppKit
import SwiftUI

/// One thing every model should know, whoever saved it.
struct Fact: Codable, Identifiable, Equatable {
    var id = UUID()
    var text: String
    var by: String          // "You", "Claude · Budget"
    var at = Date()
}

/// Facts shared with every model: Harness keeps them and puts them in each model's instructions.
/// Each model's own memory (Claude Code's, Codex's, Grok's) stays its own and is only shown.
@Observable
final class SharedMemory {
    static let shared = SharedMemory()
    private(set) var facts: [Fact] = []

    private static let file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Harness/memory.json")

    init() {
        facts = Store.shared.read([Fact].self, from: Self.file) ?? []
    }

    @discardableResult
    func add(_ text: String, by: String) -> Fact? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !facts.contains(where: { $0.text.caseInsensitiveCompare(t) == .orderedSame }) else { return nil }
        let f = Fact(text: t, by: by)
        facts.append(f); save()
        return f
    }
    func update(_ id: UUID, _ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let i = facts.firstIndex(where: { $0.id == id }) else { return }
        if t.isEmpty { facts.remove(at: i) } else { facts[i].text = t }
        save()
    }
    func importEntries(_ selection: [MemoryImport.Entry], source: String) -> [Fact] {
        var seen = Set(facts.map { MemoryImport.key($0.text) })
        var inserted: [Fact] = []
        for item in selection where item.selected && MemoryImport.valid(item.text) {
            let value = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if seen.insert(MemoryImport.key(value)).inserted {
                inserted.append(Fact(text: value, by: "You · \(source) · \(item.title.prefix(60))", at: Date()))
            }
        }
        if !inserted.isEmpty { facts.append(contentsOf: inserted); save() }
        return inserted
    }

    func undoImport(_ entries: [Fact]) {
        let imported = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0.text) })
        facts.removeAll { imported[$0.id] == $0.text }
        save()
    }

    func remove(_ id: UUID) { facts.removeAll { $0.id == id }; save() }
    func remove(text: String) { facts.removeAll { $0.text == text }; save() }

    private func save() {
        Store.shared.save(facts, to: Self.file)
    }

    /// How models save and drop facts.
    static let howTo = """
        Shared memory: facts the user wants every model in this app to know. When the user tells you something lasting \
        worth knowing in other chats (a preference, a decision, how they work, a fact about a project), add it on its own \
        line as <memory>the fact, in one short sentence</memory>. If it changes or cancels a saved fact, also add \
        <forget>that fact, exactly as listed</forget>. The app does this and hides the tags. Don't save one-off details, \
        secrets or things already listed.
        """
    /// What every model reads, after the app's own note.
    var note: String { Self.howTo + (facts.isEmpty ? "" : "\nWhat's saved:\n" + facts.map { "- " + $0.text }.joined(separator: "\n")) }

    private static let tag = try! NSRegularExpression(pattern: #"[ \t]*<(memory|forget)>([\s\S]*?)</\1>[ \t]*\n?"#)
    /// Models sometimes write a tag a little off: "<memOry>", or with an invisible character in it.
    private static let invisible = "[\\u200B-\\u200D\\u2060\\uFEFF]*"
    private static let loose = try! NSRegularExpression(
        pattern: "<" + invisible + "(/?)" + invisible + "(memory|forget)" + invisible + "\\s*>", options: .caseInsensitive)
    static func tidy(_ text: String) -> String {
        guard text.contains("<") else { return text }
        var out = text
        for m in loose.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let r = Range(m.range, in: text), let slash = Range(m.range(at: 1), in: text), let name = Range(m.range(at: 2), in: text) else { continue }
            let plain = "<\(text[slash])\(text[name].lowercased())>"
            if text[r] != plain { out.replaceSubrange(r, with: plain) }
        }
        return out
    }

    /// The reply without its tags, what to save and what to forget.
    static func take(_ raw: String) -> (String, [String], [String]) {
        let text = tidy(raw)
        guard text.contains("<memory>") || text.contains("<forget>") else { return (text, [], []) }
        let ns = text as NSString
        var save: [String] = [], forget: [String] = []
        for m in tag.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let v = ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !v.isEmpty else { continue }
            if ns.substring(with: m.range(at: 1)) == "memory" { save.append(v) } else { forget.append(v) }
        }
        let clean = tag.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: ns.length), withTemplate: "")
        return (clean.trimmingCharacters(in: .whitespacesAndNewlines), save, forget)
    }

    /// Forgets a fact a model quoted, allowing small differences ("." at the end, case).
    func forget(_ quoted: String) {
        func key(_ s: String) -> String { s.lowercased().trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)) }
        let k = key(quoted)
        let before = facts.count
        facts.removeAll { key($0.text) == k }
        if facts.count != before { save() }
    }
    /// While a reply streams: hide tags, finished, open or half-typed.
    static func hide(_ text: String) -> String {
        guard text.contains("<") else { return text }
        var clean = take(text).0
        for t in ["<memory>", "<forget>"] { if let open = clean.range(of: t) { clean = String(clean[..<open.lowerBound]) } }
        // The tag still being typed.
        // Found by scalar: an invisible character after "<" is part of the same Character.
        if let open = clean.unicodeScalars.lastIndex(of: "<"), clean.unicodeScalars.distance(from: open, to: clean.endIndex) < 14 {
            let typed = String(clean.unicodeScalars[open...].filter { !(0x200B...0x200D).contains($0.value) && $0.value != 0x2060 && $0.value != 0xFEFF }.map(Character.init)).lowercased()
            // A "<" by itself only counts at the start of a line, where tags go: "a <" is someone's maths.
            let opensLine = clean.unicodeScalars[..<open].last.map { $0 == "\n" } ?? true
            if typed.count > 1 || opensLine, "<memory>".hasPrefix(typed) || "<forget>".hasPrefix(typed) { clean = String(clean.unicodeScalars[..<open]) }
        }
        return clean
    }
}

// MARK: Each model's own memory

/// What a model's own tool remembers: a group (a project, a task group, a topic) and its files.
struct NativeMemory: Identifiable {
    var id: String { name + path }
    let name: String
    let detail: String
    let path: String
    var items: [(String, String)] = []    // name, one-line description
}

enum NativeMemories {
    static let home = GrokEngine.home

    /// Claude Code: a memory folder per project.
    static func claude() -> [NativeMemory] {
        let root = home + "/.claude/projects"
        let fm = FileManager.default
        return ((try? fm.contentsOfDirectory(atPath: root)) ?? []).compactMap { p in
            let dir = "\(root)/\(p)/memory"
            let files = ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).filter { $0.hasSuffix(".md") && $0 != "MEMORY.md" }.sorted()
            guard !files.isEmpty else { return nil }
            let items = files.map { f -> (String, String) in
                let text = (try? String(contentsOfFile: "\(dir)/\(f)", encoding: .utf8)) ?? ""
                let desc = text.split(separator: "\n").first { $0.hasPrefix("description:") }.map { String($0.dropFirst(12)).trimmingCharacters(in: .whitespaces) } ?? ""
                return (String(f.dropLast(3)).replacingOccurrences(of: "-", with: " ").capitalizedFirst, desc)
            }
            return NativeMemory(name: projectName(p, root: root), detail: files.count == 1 ? "1 note" : "\(files.count) notes", path: dir, items: items)
        }
        .sorted { $0.items.count > $1.items.count }
    }

    /// The project's folder name, from a chat's "cwd" (the folder name itself turns / and spaces into -).
    private static func projectName(_ p: String, root: String) -> String {
        let dir = "\(root)/\(p)"
        if let f = (try? FileManager.default.contentsOfDirectory(atPath: dir))?.first(where: { $0.hasSuffix(".jsonl") }),
           let h = FileHandle(forReadingAtPath: "\(dir)/\(f)") {
            let head = String(decoding: h.readData(ofLength: 65536), as: UTF8.self); try? h.close()
            if let r = head.range(of: #""cwd":"([^"]+)""#, options: .regularExpression) {
                let cwd = head[r].dropFirst(7).dropLast()
                return (String(cwd) as NSString).lastPathComponent
            }
        }
        return p.split(separator: "-").last.map(String.init) ?? p
    }

    /// Codex: one file of task groups it writes itself.
    static func codex() -> [NativeMemory] {
        let file = home + "/.codex/memories/MEMORY.md"
        guard let text = try? String(contentsOfFile: file, encoding: .utf8) else { return [] }
        var out: [NativeMemory] = []
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        for (i, l) in lines.enumerated() where l.hasPrefix("# Task Group:") {
            let scope = lines[(i + 1)...].prefix(4).first { $0.hasPrefix("scope:") }.map { String($0.dropFirst(6)).trimmingCharacters(in: .whitespaces) } ?? ""
            out.append(NativeMemory(name: String(l.dropFirst(13)).trimmingCharacters(in: .whitespaces), detail: "Task group", path: file, items: scope.isEmpty ? [] : [("", scope)]))
        }
        return out
    }

    /// Grok: topics it writes itself, for everything and per folder.
    static func grok() -> [NativeMemory] {
        let root = home + "/.grok/memory-v2"
        let fm = FileManager.default
        var dirs = ["\(root)/global/topics"]
        dirs += ((try? fm.contentsOfDirectory(atPath: "\(root)/workspaces")) ?? []).map { "\(root)/workspaces/\($0)/topics" }
        return dirs.flatMap { d in
            ((try? fm.contentsOfDirectory(atPath: d)) ?? []).filter { $0.hasSuffix(".md") }.sorted().map {
                NativeMemory(name: String($0.dropLast(3)).replacingOccurrences(of: "-", with: " ").capitalizedFirst,
                             detail: d.contains("/global/") ? "Everywhere" : "One folder", path: "\(d)/\($0)")
            }
        }
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

// MARK: Views

/// Settings › Memory.
struct MemoryTab: View {
    var nativeOnly = false
    var tabs = AnyView(EmptyView())
    @StateObject private var managing = Box(false)
    @FocusState private var inputActive: Bool
    @Environment(Accounts.self) private var accounts
    private var memory: SharedMemory { SharedMemory.shared }
    @StateObject private var adding = Box<String?>(nil)
    @StateObject private var editing = Box<UUID?>(nil)
    @StateObject private var draft = Box("")
    @StateObject private var native = Box<[Provider: [NativeMemory]]>([:])
    @StateObject private var open = Box<Set<String>>([])

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if nativeOnly {
                    tabs
                    if accounts.connected.isEmpty {
                        Text("Connect an account to view its memory.").font(Fonts.small).foregroundStyle(Palette.text2)
                    }
                    if accounts.connected.contains(.claude) { section(.claude, "Claude Code · one per project", readOnly: false) }
                    if accounts.connected.contains(.openai) { section(.openai, "Codex · written by Codex itself", readOnly: true) }
                    if accounts.connected.contains(.grok) { section(.grok, "Grok Build · written by Grok itself", readOnly: true) }
                } else {
                    MemoryImportView(tabs: tabs) {
                        adding.value = ""
                        inputActive = true
                    }
                    shared
                }
            }
            .padding(.horizontal, 26).padding(.vertical, 16)
        }
        .onChange(of: accounts.connected, initial: true) { _, connected in
            guard nativeOnly else { return }
            DispatchQueue.global(qos: .userInitiated).async {
                let all = Dictionary(uniqueKeysWithValues: connected.map { provider -> (Provider, [NativeMemory]) in
                    switch provider {
                    case .claude: (provider, NativeMemories.claude())
                    case .openai: (provider, NativeMemories.codex())
                    case .grok: (provider, NativeMemories.grok())
                    }
                })
                DispatchQueue.main.async { if connected == accounts.connected { native.value = all } }
            }
        }
    }

    private func add() {
        guard let text = adding.value, memory.add(text, by: "You") != nil else { return }
        adding.value = nil
    }

    private var shared: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Saved memories").font(Fonts.bodyStrong)
                Spacer()
                if !memory.facts.isEmpty {
                    Button(managing.value ? "Done" : "Manage") { managing.value.toggle() }
                        .buttonStyle(QuietActionStyle())
                }
            }
            VStack(spacing: 0) {
                if adding.value != nil {
                    HStack(spacing: 10) {
                        TextField("Something every model should know", text: Binding(get: { adding.value ?? "" }, set: { adding.value = $0 }))
                            .textFieldStyle(.plain).font(Fonts.panel).foregroundStyle(Palette.text)
                            .focused($inputActive).onAppear { inputActive = true }
                            .onSubmit(add).onExitCommand { adding.value = nil }
                        GhostButton(label: "Cancel") { adding.value = nil }
                        PrimaryButton(label: "Save", action: add)
                            .disabled((adding.value ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }.padding(10)
                    if let text = adding.value, memory.facts.contains(where: {
                        $0.text.caseInsensitiveCompare(text.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
                    }) {
                        Text("Already saved").font(Fonts.small).foregroundStyle(Palette.text2).padding(.bottom, 8)
                    }
                }
                ForEach(memory.facts) { f in
                    if f.id != memory.facts.first?.id || adding.value != nil { Rectangle().fill(Palette.border).frame(height: 1) }
                    factRow(f)
                }
                if memory.facts.isEmpty && adding.value == nil {
                    Text("No saved memories yet").font(Fonts.panel).foregroundStyle(Palette.text2)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                }
            }
            .padding(4)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.border))
            Text("Import a copy of selected text. You can review and edit it before any model sees it.")
                .font(Fonts.small).foregroundStyle(Palette.text2)
        }
    }

    private func factRow(_ f: Fact) -> some View {
        HStack(spacing: 10) {
            if editing.value == f.id {
                TextField("Memory", text: $draft.value, axis: .vertical)
                    .textFieldStyle(.plain).font(Fonts.panel).foregroundStyle(Palette.text)
                    .onSubmit { saveEdit(f) }.onExitCommand { editing.value = nil }
                GhostButton(label: "Cancel") { editing.value = nil }
                PrimaryButton(label: "Save") { saveEdit(f) }
                    .disabled(draft.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text(f.text).font(Fonts.panel).foregroundStyle(Palette.text).fixedSize(horizontal: false, vertical: true)
                    Text(f.by == "You" ? "Added by you" : "Saved by \(f.by)").font(Fonts.small).foregroundStyle(Palette.text2)
                }
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                .onTapGesture(count: 2) { draft.value = f.text; editing.value = f.id }
                Button("Edit") { draft.value = f.text; editing.value = f.id }.buttonStyle(QuietActionStyle())
                if managing.value { RowIcon(icon: "trash", help: "Delete") { memory.remove(f.id) } }
            }
        }.padding(.horizontal, 10).padding(.vertical, 10).frame(minHeight: 60)
    }

    private func saveEdit(_ fact: Fact) {
        guard !draft.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        memory.update(fact.id, draft.value)
        editing.value = nil
    }

    @ViewBuilder
    private func section(_ p: Provider, _ where_: String, readOnly: Bool) -> some View {
        let groups = native.value[p] ?? []
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Avatar(provider: p, size: 20)
                Text(p.agent).font(Fonts.smallStrong).foregroundStyle(Palette.text)
                let n = p == .claude ? groups.reduce(0) { $0 + $1.items.count } : groups.count
                if n > 0 { CountBadge(count: n) }
                Text(where_).font(Fonts.small).foregroundStyle(Palette.text2)
                Spacer()
                if readOnly {
                    HStack(spacing: 4) { Image(systemName: "lock").font(.system(size: 10)); Text("Read-only").font(Fonts.small) }
                        .foregroundStyle(Palette.text3)
                        .help("\(p.agent) writes this itself. Open a file to see all of it.")
                }
            }
            VStack(spacing: 0) {
                if groups.isEmpty {
                    HStack {
                        Text("Nothing yet").font(Fonts.small).foregroundStyle(Palette.text2)
                        Spacer()
                        Text("\(p.agent) saves memories as you work").font(Fonts.small).foregroundStyle(Palette.text3)
                    }
                    .padding(.horizontal, 8).frame(height: 36)
                }
                ForEach(groups) { g in group(g) }
            }
            .padding(4)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.border))
        }
    }

    private func group(_ g: NativeMemory) -> some View {
        let isOpen = open.value.contains(g.id)
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                if g.items.isEmpty { NSWorkspace.shared.open(URL(fileURLWithPath: g.path)) }
                else if isOpen { open.value.remove(g.id) } else { open.value.insert(g.id) }
            } label: {
                HStack(spacing: 8) {
                    if !g.items.isEmpty {
                        Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.text3)
                            .rotationEffect(.degrees(isOpen ? 90 : 0))
                    }
                    Text(g.name).font(Fonts.small).foregroundStyle(Palette.text).lineLimit(1)
                    Spacer()
                    Text(g.detail).font(Fonts.small).foregroundStyle(Palette.text3)
                }
                .padding(.horizontal, 8).frame(height: 36).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if isOpen {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(g.items.enumerated()), id: \.offset) { _, item in
                        VStack(alignment: .leading, spacing: 0) {
                            if !item.0.isEmpty { Text(item.0).font(Fonts.smallStrong).foregroundStyle(Palette.text) }
                            if !item.1.isEmpty { Text(item.1).font(Fonts.small).foregroundStyle(Palette.text2).fixedSize(horizontal: false, vertical: true) }
                        }
                    }
                    QuietButton(icon: "arrow.up.forward.square", label: "Open", color: Palette.text) { NSWorkspace.shared.open(URL(fileURLWithPath: g.path)) }
                }
                .padding(.leading, 28).padding(.trailing, 8).padding(.bottom, 8)
            }
        }
    }
}

private struct RowIcon: View {
    let icon: String
    let help: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 12)).foregroundStyle(Palette.text2).frame(width: 28, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help)
    }
}

/// In a reply: what the model just saved, with Undo and Edit.
/// What a reply saved to memory: one card. With several, one line that opens to the list, like Claude.
struct SavedMemoryCard: View {
    let texts: [String]
    private var memory: SharedMemory { SharedMemory.shared }
    @StateObject private var open = Box(false)

    var body: some View {
        Group {
            if texts.count == 1 {
                MemoryFactRow(text: texts[0], title: true)
            } else {
                let kept = texts.filter { t in memory.facts.contains { $0.text == t } }.count
                VStack(alignment: .leading, spacing: 0) {
                    Button { open.value.toggle() } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "brain").font(.system(size: 14)).foregroundStyle(kept == 0 ? Palette.text3 : Palette.accent)
                            Text(kept == 0 ? "Removed from memory" : "Saved \(kept) to memory").font(Fonts.smallStrong).foregroundStyle(Palette.text)
                            Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.text3)
                                .rotationEffect(.degrees(open.value ? 90 : 0))
                            Spacer(minLength: 0)
                        }
                        .padding(.leading, 12).padding(.trailing, 8).frame(height: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if open.value {
                        ForEach(texts, id: \.self) { t in
                            Rectangle().fill(Palette.border).frame(height: 1)
                            MemoryFactRow(text: t, title: false)
                        }
                    }
                }
            }
        }
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.border))
    }
}

/// One saved fact, with Undo and Edit.
private struct MemoryFactRow: View {
    let text: String
    let title: Bool
    private var memory: SharedMemory { SharedMemory.shared }
    @StateObject private var editing = Box(false)
    @StateObject private var draft = Box("")

    var body: some View {
        let fact = memory.facts.first { $0.text == text }
        HStack(spacing: 12) {
            Image(systemName: title ? "brain" : (fact == nil ? "minus.circle" : "checkmark"))
                .font(.system(size: title ? 14 : 11, weight: title ? .regular : .semibold))
                .foregroundStyle(fact == nil ? Palette.text3 : title ? Palette.accent : Palette.green).frame(width: 16)
            VStack(alignment: .leading, spacing: 0) {
                if title { Text(fact == nil ? "Removed from memory" : "Saved to memory").font(Fonts.smallStrong).foregroundStyle(Palette.text) }
                if editing.value, let fact {
                    TextField("", text: $draft.value, axis: .vertical).textFieldStyle(.plain).font(Fonts.small).foregroundStyle(Palette.text)
                        .onSubmit { memory.update(fact.id, draft.value); editing.value = false }
                        .onExitCommand { editing.value = false }
                } else {
                    Text(fact?.text ?? text).font(Fonts.small).foregroundStyle(Palette.text2).strikethrough(fact == nil)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let fact, !editing.value {
                QuietButton(icon: nil, label: "Undo", color: Palette.text) { memory.remove(fact.id) }
                QuietButton(icon: nil, label: "Edit", color: Palette.text) { draft.value = fact.text; editing.value = true }
            }
        }
        .padding(.leading, 12).padding(.trailing, 8).padding(.vertical, title ? 12 : 8)
    }
}
