import SwiftUI
import UniformTypeIdentifiers

enum MemoryImport {
    static let maxBytes = 1_048_576
    struct Entry: Identifiable {
        let id = UUID()
        let title: String
        var text: String
        var duplicate = false
        var selected = false
    }

    enum Issue: LocalizedError {
        case unsupported, unreadable, empty, large, tooMany
        var errorDescription: String? {
            switch self {
            case .unsupported: "Choose a Markdown (.md, .markdown) or plain text (.txt) file."
            case .unreadable: "Couldn’t read that file. Try exporting it as UTF-8 text."
            case .empty: "No text to import."
            case .large: "Use a file up to 1 MB."
            case .tooMany: "More than 500 entries. Import a smaller section."
            }
        }
    }

    static func read(_ file: URL) throws -> String {
        guard file.isFileURL, ["md","markdown","txt"].contains(file.pathExtension.lowercased()) else { throw Issue.unsupported }
        let opened = file.startAccessingSecurityScopedResource()
        defer { if opened { file.stopAccessingSecurityScopedResource() } }
        let attrs = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard attrs.isRegularFile == true, attrs.isSymbolicLink != true else { throw Issue.unreadable }
        guard (attrs.fileSize ?? 0) <= maxBytes else { throw Issue.large }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: maxBytes + 1), !data.isEmpty else { throw Issue.empty }
        guard data.count <= maxBytes else { throw Issue.large }
        guard let string = String(data: data, encoding: .utf8), !string.contains("\0") else { throw Issue.unreadable }
        return string
    }

    static func key(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func parse(_ text: String, markdown: Bool, existing: [String]) throws -> [Entry] {
        guard text.utf8.count <= maxBytes else { throw Issue.large }
        guard !text.contains("\0") else { throw Issue.unreadable }
        var rows: [Entry] = []
        var known = Set(existing.map(key))
        var heading = "", lines: [String] = []
        func flush() throws {
            let content = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            lines.removeAll()
            guard !content.isEmpty else { return }
            guard rows.count < 500 else { throw Issue.tooMany }
            let duplicate = !known.insert(key(content)).inserted
            rows.append(Entry(title: heading.isEmpty ? "Entry \(rows.count + 1)" : heading, text: content, duplicate: duplicate))
        }
        var fence: String?
        let clean = text.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}"))
        for line in clean.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if markdown && (trimmed.hasPrefix("~~~") || trimmed.hasPrefix("\u{60}\u{60}\u{60}")) {
                let marker = String(trimmed.prefix(3))
                if fence == marker { fence = nil } else if fence == nil { fence = marker }
            }
            if markdown, fence == nil, trimmed.hasPrefix("#") {
                let hashes = trimmed.prefix(while: { $0 == "#" }).count
                if hashes <= 6, trimmed.dropFirst(hashes).first?.isWhitespace == true {
                    try flush()
                    heading = trimmed.dropFirst(hashes).trimmingCharacters(in: .whitespaces)
                    continue
                }
            }
            if trimmed.isEmpty && heading.isEmpty && fence == nil { try flush() }
            else { lines.append(String(line)) }
        }
        try flush()
        guard !rows.isEmpty else { throw Issue.empty }
        return rows
    }

    static func valid(_ text: String) -> Bool {
        !key(text).isEmpty && text.count <= 4000 && !text.contains("\0") &&
        SharedMemory.tidy(text).range(of: #"(?i)<\s*/?\s*(memory|forget|system-reminder|tool_call|user_instructions)\b"#, options: .regularExpression) == nil
    }
}

struct MemoryImportView: View {
    let tabs: AnyView
    let add: () -> Void
    private enum Stage { case idle, select, edit, paste }
    @StateObject private var stage = Box(Stage.idle)
    @StateObject private var source = Box("")
    @StateObject private var rows = Box<[MemoryImport.Entry]>([])
    @Environment(Accounts.self) private var accounts
    @StateObject private var issue = Box<String?>(nil)
    @StateObject private var target = Box(false)
    @StateObject private var pasted = Box("")
    @StateObject private var saved = Box<[Fact]>([])
    private let memory = SharedMemory.shared
    private var selection: [MemoryImport.Entry] { rows.value.filter(\.selected) }
    // Shared memory travels with model instructions, including when sent in one process argument.
    private var fitsInInstructions: Bool {
        let selectedBytes = selection.reduce(0) { $0 + $1.text.utf8.count + 3 }
        return memory.facts.reduce(selectedBytes) { $0 + $1.text.utf8.count + 3 } <= 32_768
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                tabs
                Spacer(minLength: 0)
                if stage.value == .idle {
                    SecondaryButton(label: "Add a memory", action: add)
                    PrimaryButton(label: "Import file…", action: choose)
                } else { GhostButton(label: "Cancel", action: reset) }
            }
            HStack(spacing: 6) {
                ForEach(accounts.connected, id: \.self) { Avatar(provider: $0, size: 24) }
                Text("Shared with every model across chats").foregroundStyle(Palette.text2)
            }
            if let error = issue.value { Text(error).foregroundStyle(Palette.red) }
            if !saved.value.isEmpty {
                HStack {
                    Text("Saved \(saved.value.count) from \(source.value)").lineLimit(1).foregroundStyle(Palette.green)
                    Spacer()
                    Button("Undo") {
                        memory.undoImport(saved.value)
                        saved.value = []
                    }.buttonStyle(QuietActionStyle())
                }
            }
            switch stage.value {
            case .idle: dropArea
            case .select, .edit: review
            case .paste:
                TextEditor(text: $pasted.value).scrollContentBackground(.hidden).font(Fonts.body).frame(height: 120).padding(8).background(Palette.surface)
                SecondaryButton(label: "Preview") { preview(pasted.value, name: "Pasted text", markdown: true) }
            }
        }.font(Fonts.small)
    }

    private var dropArea: some View {
        VStack(spacing: 8) {
            Text(target.value ? "Drop to preview" : "Drop a file here").font(Fonts.bodyStrong)
            Text("Markdown (.md, .markdown) or plain text (.txt) · Up to 1 MB").foregroundStyle(Palette.text2)
            HStack {
                SecondaryButton(label: "Choose file…", action: choose)
                GhostButton(label: "Paste text…") { reset(); stage.value = .paste }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 130)
        .background(target.value ? Palette.accentSoft : Palette.surface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(target.value ? Palette.accent : Palette.borderStrong,
                                                          style: StrokeStyle(lineWidth: 1, dash: [6, 4])))
        .dropDestination(for: URL.self) { urls, _ in
            guard urls.count == 1, let file = urls.first else { issue.value = "Choose one file at a time."; return false }
            load(file); return true
        } isTargeted: { target.value = $0 }
    }

    private var review: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(source.value).font(Fonts.bodyStrong).lineLimit(1)
            Text(stage.value == .select ? "Choose entries. Keep passwords and private details out." :
                    "Only this text will be shared. Later file changes won’t sync.").foregroundStyle(Palette.text2)
            ForEach($rows.value) { $entry in
                if stage.value == .edit && entry.selected {
                    HStack {
                        Text(entry.title).font(Fonts.smallStrong).lineLimit(1)
                        Spacer()
                        Button("Remove") { entry.selected = false; if selection.isEmpty { stage.value = .select } }.buttonStyle(QuietActionStyle())
                    }
                    TextEditor(text: $entry.text).scrollContentBackground(.hidden).font(Fonts.body).frame(height: 88)
                        .padding(6).background(Palette.surface, in: RoundedRectangle(cornerRadius: 8))
                    if !MemoryImport.valid(entry.text) { Text("Enter 1–4,000 characters without control tags.").foregroundStyle(Palette.red) }
                } else if stage.value == .select {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(entry.title).font(Fonts.smallStrong).lineLimit(1)
                            Text(entry.text).lineLimit(3).foregroundStyle(Palette.text2)
                        }
                        Spacer()
                        if entry.duplicate { Text("Already listed").foregroundStyle(Palette.text2) }
                        else { Switch(on: $entry.selected).accessibilityLabel(entry.title) }
                    }.padding(12).background(Palette.surface, in: RoundedRectangle(cornerRadius: 8))
                }
            }
            if stage.value == .edit && !fitsInInstructions {
                Text("Shared memory would exceed 32 KB. Shorten or remove entries.").foregroundStyle(Palette.red)
            }
            HStack {
                if stage.value == .edit { GhostButton(label: "Back") { stage.value = .select } }
                Text("\(selection.count) selected").foregroundStyle(Palette.text2)
                Spacer()
                if stage.value == .select {
                    PrimaryButton(label: "Review") { stage.value = .edit; issue.value = nil }.disabled(selection.isEmpty)
                } else {
                    PrimaryButton(label: "Save memories") { commit() }
                        .disabled(selection.isEmpty || !fitsInInstructions || !selection.allSatisfy { MemoryImport.valid($0.text) })
                }
            }
        }
    }

    private func reset() {
        rows.value = []; stage.value = .idle; issue.value = nil; pasted.value = ""
    }
    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["md","markdown","txt"].compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK, let file = panel.url else { return }
        load(file)
    }
    private func load(_ file: URL) {
        do { preview(try MemoryImport.read(file), name: file.lastPathComponent, markdown: file.pathExtension.lowercased() != "txt") }
        catch { issue.value = error.localizedDescription }
    }
    private func preview(_ text: String, name: String, markdown: Bool) {
        do {
            let result = try MemoryImport.parse(text, markdown: markdown, existing: memory.facts.map(\.text))
            rows.value = result; source.value = name; issue.value = nil; saved.value = []; stage.value = .select
        } catch { issue.value = error.localizedDescription }
    }
    private func commit() {
        guard fitsInInstructions else { return }
        let result = memory.importEntries(selection, source: source.value)
        guard !result.isEmpty else { issue.value = "No new entries to save."; return }
        saved.value = result; reset()
    }
}
