import SwiftUI
import QuickLook

struct ChatFile: Identifiable {
    enum Kind: String, CaseIterable { case attached = "Attachments", results = "Results", code = "Code" }
    let kind: Kind
    let title: String
    let author: String
    let message: UUID
    var file: URL?
    var code: String?
    var ordinal = 0
    var id: String { message.uuidString + kind.rawValue + (file?.path ?? String(ordinal)) }

    static func collect(_ messages: [ChatMessage], in folder: URL) -> [Self] {
        var items = [Self]()
        var ids = Set<String>()
        for m in messages.reversed() where m.author != .notice {
            let author = m.author == .you ? "You" : m.agent
            func add(_ path: String, _ kind: Kind) {
                guard !path.isEmpty && !path.contains("://") else { return }
                let raw = (path as NSString).expandingTildeInPath
                let url = URL(fileURLWithPath: raw, isDirectory: false, relativeTo: folder).standardizedFileURL
                let item = Self(kind: kind, title: url.lastPathComponent, author: author, message: m.id, file: url)
                if ids.insert(item.id).inserted { items.append(item) }
            }
            for path in m.files ?? [] { add(path, .attached) }
            for step in m.steps ?? [] where !step.failed {
                if step.kind == .edit, let path = step.detail { add(path, .results) }
                if let image = step.image { add(image, .results) }
            }
            guard m.text.contains("\u{60}\u{60}\u{60}") || m.text.contains("![") else { continue }
            for (i, block) in Markdown.blocks(m.text).enumerated() {
                switch block {
                case .code(let language, let text):
                    items.append(Self(kind: .code, title: language.isEmpty ? "Code block" : language,
                                      author: author, message: m.id, code: text, ordinal: i))
                case .image(let path, _) where m.author == .claude:
                    add(path.removingPercentEncoding ?? path, .results)
                default: break
                }
            }
        }
        return items
    }
}

struct ChatFilesView: View {
    @Environment(AppModel.self) private var model
    let session: Session
    @StateObject private var expanded = Box(false)
    @StateObject private var kind = Box<ChatFile.Kind?>(nil)
    @StateObject private var author = Box<String?>(nil)
    @StateObject private var preview = Box<URL?>(nil)
    @StateObject private var count = Box(8)
    @StateObject private var copied = Box<String?>(nil)

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { expanded.value.toggle() } label: {
                HStack {
                    Image(systemName: "doc.on.doc")
                    Text("Files and results").font(Fonts.bodyStrong)
                    Spacer()
                    Image(systemName: expanded.value ? "chevron.up" : "chevron.down").font(.system(size: 10))
                }.frame(height: 28).contentShape(Rectangle())
            }.buttonStyle(.plain).foregroundStyle(Palette.text)
            if expanded.value { results }
        }.quickLookPreview($preview.value)
    }

    @ViewBuilder private var results: some View {
        let items = ChatFile.collect(session.messages, in: session.folder)
        let authors = Set(items.map(\.author)).sorted()
        let visible = items.filter { (kind.value == nil || $0.kind == kind.value) && (author.value == nil || $0.author == author.value) }
        HStack {
            Picker("Type", selection: $kind.value) {
                Text("All types").tag(ChatFile.Kind?.none)
                ForEach(ChatFile.Kind.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
            }.labelsHidden()
            Picker("From", selection: $author.value) {
                Text("Everyone").tag(String?.none)
                ForEach(authors, id: \.self) { Text($0).tag(Optional($0)) }
            }.labelsHidden()
        }.controlSize(.small)
        if visible.isEmpty {
            Text("No matching files or code").font(Fonts.small).foregroundStyle(Palette.text3)
        }
        ForEach(visible.prefix(count.value)) { item in row(item) }
        if visible.count > count.value {
            Button("Show more") { count.value += 16 }.buttonStyle(.plain).font(Fonts.small).foregroundStyle(Palette.accent)
        }
    }

    private func row(_ item: ChatFile) -> some View {
        HStack(spacing: 6) {
            Button { session.jumpTarget = item.message } label: {
                HStack(spacing: 8) {
                    Image(systemName: item.code != nil ? "chevron.left.forwardslash.chevron.right" : item.kind == .attached ? "paperclip" : "doc")
                        .frame(width: 16)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.title).font(Fonts.panel).lineLimit(1).truncationMode(.middle)
                        Text(item.author).font(Fonts.small).foregroundStyle(Palette.text3).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                }.contentShape(Rectangle())
            }.help("Jump to message").accessibilityLabel("Jump to \(item.title) from \(item.author)")
            if let url = item.file {
                control("eye", "Quick Look") { reveal(url, quickLook: true) }
                control("folder", "Show in Finder") { reveal(url, quickLook: false) }
            } else if let code = item.code {
                control(copied.value == item.id ? "checkmark" : "doc.on.doc", "Copy code") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                    copied.value = item.id
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { if copied.value == item.id { copied.value = nil } }
                }
            }
        }.buttonStyle(.plain).foregroundStyle(Palette.text2).padding(.vertical, 3)
        .help(item.file?.path ?? item.title)
    }

    private func control(_ icon: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon).frame(width: 24, height: 26).contentShape(Rectangle()) }
            .help(title).accessibilityLabel(title)
    }

    private func reveal(_ url: URL, quickLook: Bool) {
        guard FileManager.default.fileExists(atPath: url.path) else {
            model.banner = "“\(url.lastPathComponent)” is no longer at this location."
            return
        }
        if quickLook { preview.value = url }
        else { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }
}
