import SwiftUI
import WebKit

/// A page Claude made (Artifact tool), shown live in the chat. Open sends it to the browser; Expand makes it taller.
struct PageCard: View {
    let step: Step
    @StateObject private var tall = Box(false)

    private var file: URL? { step.detail.map { URL(fileURLWithPath: $0) } }
    private var link: URL? { step.urls?.first.flatMap(URL.init(string:)) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "macwindow").font(.system(size: 14)).foregroundStyle(Palette.text2)
                VStack(alignment: .leading, spacing: 0) {
                    Text(step.title).font(Fonts.smallStrong).foregroundStyle(Palette.text).lineLimit(1)
                    Text(link == nil ? "Page" : "Page · published to claude.ai, private to you")
                        .font(Fonts.small).foregroundStyle(Palette.text2).lineLimit(1)
                }
                Spacer()
                if let target = link ?? file {
                    QuietButton(icon: "arrow.up.right.square", label: "Open", color: Palette.text2) { NSWorkspace.shared.open(target) }
                }
                QuietButton(icon: tall.value ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                            label: tall.value ? "Smaller" : "Expand", color: Palette.text2) { tall.value.toggle() }
            }
            .padding(.leading, 12).padding(.trailing, 8).frame(minHeight: 48)
            Rectangle().fill(Palette.border).frame(height: 1)
            if let file, FileManager.default.fileExists(atPath: file.path) {
                PageView(file: file).frame(height: tall.value ? 720 : 360)
            } else {
                Text(step.done ? "The page file is gone; Open shows the published copy." : "Making the page…")
                    .font(Fonts.small).foregroundStyle(Palette.text3)
                    .frame(maxWidth: .infinity, minHeight: 80)
            }
        }
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 12))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.border))
    }
}

/// The page itself: a web view of the local file, scrollable, with links going to the browser.
private struct PageView: NSViewRepresentable {
    let file: URL

    func makeNSView(context: Context) -> WKWebView {
        let web = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        web.navigationDelegate = context.coordinator
        web.setValue(false, forKey: "drawsBackground")
        web.loadFileURL(file, allowingReadAccessTo: file.deletingLastPathComponent())
        context.coordinator.loaded = file
        return web
    }

    func updateNSView(_ web: WKWebView, context: Context) {
        guard context.coordinator.loaded != file else { return }
        context.coordinator.loaded = file
        web.loadFileURL(file, allowingReadAccessTo: file.deletingLastPathComponent())
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var loaded: URL?
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if action.navigationType == .linkActivated, let url = action.request.url, !url.isFileURL {
                NSWorkspace.shared.open(url)
                decisionHandler(.cancel)
            } else {
                decisionHandler(.allow)
            }
        }
    }
}

/// Something that happened to the conversation, not in it: compaction, retries, limits.
struct NoticeLine: View {
    let message: ChatMessage

    var body: some View {
        let warn = message.warn ?? false
        let parts = message.text.components(separatedBy: " · ")
        HStack(spacing: 12) {
            Rectangle().fill(Palette.border).frame(height: 1)
            HStack(spacing: 8) {
                Image(systemName: warn ? (message.text.contains("limit") ? "exclamationmark.circle" : "arrow.clockwise")
                      : message.text.hasPrefix("Switched") ? "arrow.left.arrow.right" : "rectangle.compress.vertical")
                    .font(.system(size: 11)).foregroundStyle(warn ? Palette.amber : Palette.text2)
                (Text(parts[0]).foregroundColor(Palette.text2)
                 + Text(parts.count > 1 ? " · " + parts.dropFirst().joined(separator: " · ") : "").foregroundColor(Palette.text3))
                    .font(Fonts.small).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            .layoutPriority(1)
            Rectangle().fill(Palette.border).frame(height: 1)
        }
        .frame(minHeight: 20)
    }
}

struct UsageNoticeLine: View {
    let message: ChatMessage
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Rectangle().fill(Palette.border).frame(height: 1)
            HStack(spacing: 6) {
                if let notice = message.usageNotice {
                    Avatar(provider: notice.provider, size: 16).accessibilityHidden(true)
                    (Text(notice.provider.name).font(Fonts.smallStrong).foregroundColor(notice.provider.tint)
                     + Text("   \(notice.percent)%").foregroundColor(Palette.amber)
                     + Text(" of \(notice.window) limit used").foregroundColor(Palette.text2)
                     + Text(" · resets \(notice.reset)").foregroundColor(Palette.text3))
                } else {
                    Text("Provider unknown · \(message.text)").foregroundStyle(Palette.text2)
                }
            }
            .font(Fonts.small).fixedSize(horizontal: false, vertical: true).layoutPriority(1)
            Button(action: dismiss) {
                Image(systemName: "xmark").font(.system(size: 10, weight: .medium))
                    .frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain).foregroundStyle(Palette.text3)
            .accessibilityLabel("Dismiss \(message.usageNotice?.provider.name ?? "") usage warning")
            .help("Dismiss this warning")
            Rectangle().fill(Palette.border).frame(height: 1)
        }
    }
}

/// An edit's change: removed lines red, added green, unchanged grey. Folds after 40 lines.
struct DiffView: View {
    let diff: String
    @StateObject private var all = Box(false)

    var body: some View {
        let lines = Self.trim(diff.components(separatedBy: "\n"))
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array((all.value ? lines : Array(lines.prefix(40))).enumerated()), id: \.offset) { _, l in
                let sign = l.first ?? " "
                HStack(alignment: .top, spacing: 12) {
                    Text(sign == " " ? " " : String(sign == "-" ? "−" : sign))
                        .foregroundStyle(sign == "+" ? Palette.green : sign == "-" ? Palette.red : Palette.text3)
                    Text(String(l.dropFirst())).foregroundStyle(sign == " " || sign == "…" ? Palette.text2 : Palette.text)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .font(Fonts.mono)
                .padding(.horizontal, 12).frame(minHeight: 20)
                .background(sign == "+" ? Palette.green.opacity(0.12) : sign == "-" ? Palette.red.opacity(0.12) : .clear)
            }
            if lines.count > 40 {
                Button(all.value ? "Show less" : "Show all \(lines.count) lines") { all.value.toggle() }
                    .buttonStyle(.plain).font(Fonts.smallStrong).foregroundStyle(Palette.accent)
                    .padding(.horizontal, 12).padding(.vertical, 8)
            }
        }
        .textSelection(.enabled)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.bg)
    }

    /// Keep three lines of context around each change; longer unchanged runs fold to "…".
    static func trim(_ lines: [String]) -> [String] {
        let changed = lines.indices.filter { lines[$0].first == "+" || lines[$0].first == "-" }
        guard !changed.isEmpty else { return Array(lines.prefix(12)) }
        var keep = Set<Int>()
        for i in changed { for j in max(0, i - 3)...min(lines.count - 1, i + 3) { keep.insert(j) } }
        var out: [String] = [], last = -1
        for i in keep.sorted() {
            if last >= 0, i > last + 1 { out.append("…") }
            out.append(lines[i]); last = i
        }
        return out
    }
}

/// The / menu over the message bar: skills first, then commands, filtered by what you type.
struct SlashMenu: View {
    let items: [SlashCommand]
    let selected: Int
    let pick: (SlashCommand) -> Void

    static func matches(_ all: [SlashCommand], query: String) -> [SlashCommand] {
        let q = query.lowercased()
        let hits = q.isEmpty ? all : all.filter { $0.name.lowercased().contains(q) || $0.detail.lowercased().contains(q) }
        // Names that start with what you typed come first.
        return hits.sorted { a, b in
            let ap = a.name.lowercased().hasPrefix(q), bp = b.name.lowercased().hasPrefix(q)
            return ap != bp ? ap : a.name < b.name
        }
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(items.prefix(60).enumerated()), id: \.element.name) { i, c in
                        Button { pick(c) } label: {
                            HStack(spacing: 12) {
                                Text("/" + c.name).font(Fonts.smallStrong).foregroundStyle(Palette.text).lineLimit(1)
                                Text(c.detail).font(Fonts.small).foregroundStyle(Palette.text2).lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 8).frame(height: 36)
                            .background(i == selected ? Palette.surface2 : .clear, in: RoundedRectangle(cornerRadius: 8))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(i)
                    }
                }
                .padding(4)
            }
            .scrollIndicators(.hidden)
            // Up to eight rows show; more scroll.
            .frame(height: CGFloat(min(items.count, 8)) * 36 + 8)
            .onChange(of: selected) { proxy.scrollTo(selected) }
        }
        .background(RoundedRectangle(cornerRadius: 12).fill(Palette.surface).shadow(color: .black.opacity(0.35), radius: 16, y: 8))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.border))
    }
}
