import SwiftUI

enum LocalPreview {
    private static let link = try! NSRegularExpression(
        pattern: #"(?i)(?<![\w:/])https?://(?:localhost|127\.0\.0\.1|0\.0\.0\.0|\[::1\])(?::[0-9]{1,5})?(?=[/?#\s"'<>()\[\]\x60,;!*\\]|[.](?:\s|$)|$)(?:[/?#][^\s"'<>()\[\]\x60,\\]*)?"#)

    static func page(_ url: URL) -> URL? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              ["http", "https"].contains(parts.scheme?.lowercased()),
              parts.user == nil, parts.password == nil,
              let host = parts.host?.lowercased(),
              ["localhost", "127.0.0.1", "0.0.0.0", "[::1]", "::1"].contains(host),
              parts.port.map({ (1...65535).contains($0) }) ?? true,
              !VideoPreview.supports(url) else { return nil }
        if host == "0.0.0.0" { parts.host = "localhost" }
        return parts.url
    }

    static func last(in text: String) -> URL? {
        guard text.contains("://") else { return nil }
        let s = text as NSString
        for match in link.matches(in: text, range: NSRange(location: 0, length: s.length)).reversed() {
            let raw = s.substring(with: match.range).trimmingCharacters(in: CharacterSet(charactersIn: ".;:!*"))
            if let url = URL(string: raw), let local = page(url) { return local }
        }
        return nil
    }

    // A link alone is never permission to run a request on the user's Mac.
    // Only reveal a page already in this chat or the root of a freshly started dev server.
    static func automatic(_ messages: [ChatMessage], current: URL?) -> URL? {
        guard let start = messages.lastIndex(where: { $0.author == .you }),
              messages[start].linked != true, messages[start].checkIn == nil,
              messages[start].text.range(of: #"(?i)\b(?:no (?:tools|windows?|browser|preview)|read.only|(?:do not|don['’]t|never|without|avoid) (?:auto[- ]?)?(?:open|launch|show|preview)|(?:link|url) only)\b"#, options: .regularExpression) == nil,
              let last = messages.last(where: { $0.author != .notice }), last.author == .claude,
              !last.stopped, last.error == nil, last.linked != true else { return nil }
        let replies = messages[(start + 1)...].filter { $0.author == .claude && !$0.stopped && $0.error == nil && $0.linked != true }
        guard let target = replies.reversed().lazy.compactMap({ Self.last(in: $0.text) }).first else { return nil }
        if let current { return current == target ? current : nil }
        guard let port = target.port, port >= 1024, target.path.isEmpty || target.path == "/",
              target.query == nil, target.fragment == nil else { return nil }
        for step in replies.flatMap({ $0.steps ?? [] }) where step.kind == .command && step.done && !step.failed {
            let cmd = step.detail ?? step.title
            guard cmd.range(of: #"(?i)(?:^|&&\s*|;\s*|\n\s*|^Ran\s+)(?:npm run (?:dev|start|preview)|npm start|(?:bun|pnpm|yarn) (?:run )?(?:dev|start|preview)|(?:npx )?vite|python3? -m http\.server|swift run)(?:\s|$)"#, options: .regularExpression) != nil,
                  let output = step.output, let url = Self.last(in: output),
                  url.scheme == target.scheme, url.host == target.host, url.port == port,
                  url.path.isEmpty || url.path == "/", url.query == nil, url.fragment == nil else { continue }
            return target
        }
        return nil
    }

    static func open(_ url: URL, in session: Session, model: AppModel) {
        guard model.selected === session else { return }
        let tab = Browser.tab(for: session)
        if tab.web.url != url { tab.open(url.absoluteString) }
        model.openPanel(.browser)
    }

    @MainActor static func revealResult(in session: Session, model: AppModel) {
        func canReveal() -> Bool {
            NSApp.isActive && model.selected === session && !session.deleted && !session.isWorking &&
                session.access != .plan && !session.restricted && !PictureViewer.shared.isOpen &&
                !session.hasDraft && !session.showBookmarks && !model.focusMode &&
                !model.showSettings && !model.showSetup && !model.showReport &&
                session.turns.isEmpty && session.sideRuns.isEmpty && session.queued.isEmpty &&
                session.plan?.live != true && (!model.detailsVisible || [.browser, .overview].contains(model.panelTab))
        }
        guard canReveal(), let reply = session.lastNonAdvisory?.id,
              let page = automatic(session.messages, current: Browser.tabs[session.id]?.web.url) else { return }
        Task { @MainActor in
            guard await SeeIt.answers(page), canReveal(), session.lastNonAdvisory?.id == reply,
                  Browser.tabs[session.id]?.web.url.map({ $0 == page }) ?? true else { return }
            open(page, in: session, model: model)
        }
    }
}
