import Foundation

private final class TestShareVault: ShareVault {
    var saved = [UUID: ShareOwner]()
    var locked = false
    func read(_ id: UUID) throws -> ShareOwner? { saved[id] }
    func save(_ owner: ShareOwner, for id: UUID) throws {
        guard !locked, saved[id] == nil else { throw ShareError.storage }
        saved[id] = owner
    }
    func remove(_ id: UUID) throws { saved[id] = nil }
}

private actor UnreliableLink: ShareRemote {
    var info: ShareInfo?
    var failRevocation = true
    func create(_ owner: ShareOwner, data: Data) async throws -> ShareInfo {
        let snapshot = try JSONDecoder().decode(ShareSnapshot.self, from: data)
        if let info {
            guard info.id == owner.publicID else { throw ShareError.invalid }
            return info
        }
        info = ShareInfo(id: owner.publicID, title: snapshot.title, count: snapshot.messages.count)
        throw URLError(.networkConnectionLost)
    }
    func current(_ owner: ShareOwner) async throws -> ShareInfo? { info }
    func revoke(_ owner: ShareOwner) async throws {
        if failRevocation { failRevocation = false; throw URLError(.notConnectedToInternet) }
        info = nil
    }
}

@MainActor func shareParity(_ app: AppModel, work: URL) {
    func wait(_ predicate: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(8)
        while !predicate() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return predicate()
    }
    func fixture() -> Session {
        let parent = UUID()
        var user = ChatMessage(author: .you, text: "Check the total.\n\nEarlier Meldryn session: " + parent.uuidString)
        user.files = ["/private/hidden-order.png"]
        user.quote = "hidden prior reply"
        var answer = ChatMessage(author: .claude, text: "Total is **84**. <script>hiddenJS()</script>")
        answer.speaker = "gpt-6.3-astra"
        answer.role = "Lead"
        answer.thinking = "hidden thoughts"
        answer.steps = [Step(id: "0", kind: .command, tool: "hidden tool", title: "hidden title", output: "hidden output")]
        answer.memories = ["hidden memory"]
        var review = ChatMessage(author: .claude, text: "Confirmed.")
        review.speaker = "grok-4.7"
        review.role = "Reviewer"
        review.step = UUID()
        var linked = ChatMessage(author: .you, text: "hidden linked")
        linked.linked = true
        var automated = ChatMessage(author: .you, text: "hidden check-in")
        automated.checkIn = UUID()
        var report = ChatMessage(author: .notice, text: "Team")
        report.report = TeamReport(final: true, done: [.init(model: "opus", text: "Verified.")],
                                   decided: [], minutes: 1, stepsDone: 1, stepsTotal: 1)
        let s = Session(record: SessionRecord(id: UUID(), title: "Test order", updated: Date(),
            messages: [user, answer, review, linked, automated, report, ChatMessage(author: .notice, text: "hidden notice")],
            model: "gpt-6.3-astra", effort: "medium", folder: work.path, unread: false))
        s.chatState.continuedFrom = parent
        s.live = "hidden stream"
        s.queued = [QueuedMessage(text: "hidden queue")]
        return s
    }

    let s = fixture()
    let preview = ShareSnapshot(s)
    let wire = String(decoding: try! preview.encoded(), as: UTF8.self)
    check("share: preview is a strict public projection", !wire.contains("hidden ") && !wire.contains("/private/") &&
          !wire.contains("Earlier Meldryn") && !wire.contains(s.id.uuidString) && preview.messages.count == 4 &&
          preview.messages.first?.text == "Check the total.", "no files, metadata, notices, tool activity, reasoning, queue or linked prompts")
    check("share: provider and role attribution", preview.messages.compactMap(\.provider) == [.openai, .grok, .claude]
          && preview.messages.compactMap(\.role) == ["Lead", "Reviewer", "Done"], "including team report")
    let invalidOrigins = ["http://example.test", "https://user@host.test", "https://host.test/else", "https://host.test/?admin", "file:///tmp"]
    check("share: restrict endpoints", invalidOrigins.allSatisfy { ShareOwner.validOrigin($0) == nil }
          && ShareOwner.validOrigin("https://share.example") != nil, "HTTPS origin or explicit loopback")
    let origin = URL(string: "https://share.example")!
    let identity = try! ShareOwner(origin: origin)
    func rejected(_ method: String, _ status: Int, _ body: String, headers: [String: String] = [:]) -> Bool {
        let response = HTTPURLResponse(url: origin, statusCode: status, httpVersion: nil, headerFields: headers)!
        do {
            _ = try ShareService.result(response, data: Data(body.utf8), method: method, owner: identity)
            return false
        } catch ShareError.unavailable { return true }
        catch { return false }
    }
    check("share: ignore generic proxy failures", rejected("GET", 404, "<html>missing</html>") &&
          rejected("GET", 410, "<html>gone</html>") && rejected("DELETE", 204, ""),
          "a status code alone cannot discard the owner credential")
    check("share: reject another link’s receipts", rejected("GET", 410, #"{"id":"other","state":"revoked"}"#) &&
          rejected("DELETE", 204, "", headers: ["X-Meldryn-Revoked": "other"]) &&
          rejected("POST", 201, #"{"id":"other","count":4,"title":"Test order"}"#), "all receipts must match the owner")
    let vault = TestShareVault()
    let remote = UnreliableLink()
    let longChat = fixture()
    let turns = (1...60).flatMap { index in
        [ChatMessage(author: .you, text: "Question \(index)"),
         ChatMessage(author: .claude, text: "Beginning \(index).\nSecond line.\nEnd \(index).", speaker: "gpt-6.3-astra",
                     step: index.isMultiple(of: 2) ? UUID() : nil)]
    }
    longChat.messages = turns
    longChat.bookmarks = [turns[59].id]
    longChat.jumpTarget = turns[59].id
    longChat.replying = turns[59].id
    let whole = ChatSharing(session: longChat, origin: origin, vault: vault, remote: remote)
    whole.begin()
    let payload = try? JSONDecoder().decode(ShareSnapshot.self, from: whole.snapshot.encoded())
    check("share: the whole conversation goes into one link", whole.phase == .preview &&
          whole.snapshot.messages.map(\.text) == turns.map(\.text) && payload == whole.snapshot,
          "every line of all 120 messages in order, including folded team replies, regardless of bookmark or scroll position")
    whole.close()
    let restored = ChatSharing(session: s, origin: origin, vault: vault, remote: remote, expectsOwner: true)
    restored.begin()
    restored.create()
    check("share: missing ownership cannot overwrite a link", restored.phase == .failed && vault.saved.isEmpty,
          "warn that the previous link could still be live")
    let index = ShareIndex(support: work)
    try! index.mark(s.id, active: true)
    check("share: durable local marker", ShareIndex(support: work).ids.contains(s.id), "independent of chat edits and preferences")
    try! index.mark(s.id, active: false)
    check("share: revocation removes marker", !index.ids.contains(s.id), "unblocks deletion")
    let bad = fixture()
    bad.messages[0].text = "Bad\0input"
    check("share: invalid message", (try? ShareSnapshot(bad).encoded()) == nil, "reject invalid fields before issuing a credential")
    let missing = ChatSharing(session: s, origin: nil, vault: vault, remote: remote)
    missing.begin()
    missing.create()
    check("share: no configured host", missing.phase == .failed && vault.saved.isEmpty && !missing.canRetry, "never guesses an upload destination")
    var marked = false, closed = false
    var copied = "", opened: URL?
    let dialog = ChatSharing(session: s, origin: origin, vault: vault, remote: remote,
        clipboard: { copied = $0; return true }, browser: { opened = $0 }, mark: { marked = $0 }, dismiss: { closed = true })
    dialog.begin()
    dialog.open()
    dialog.copy()
    dialog.stop()
    check("share: preview is passive", vault.saved.isEmpty && dialog.phase == .preview && copied.isEmpty && opened == nil, "actions require a created link")
    vault.locked = true
    dialog.create()
    check("share: fail closed if Keychain write fails", dialog.phase == .failed && !marked && vault.saved.isEmpty, "no upload without a durable owner")
    vault.locked = false
    s.messages.append(ChatMessage(author: .you, text: "Newer private question"))
    dialog.retry()
    dialog.create()
    dialog.close()
    check("share: lost response preserves credentials", wait { dialog.phase == .failed } && marked && !closed &&
          vault.saved.count == 1 && dialog.canStop, "no duplicate POST or dismissal while creating")
    guard let key = vault.saved[s.id] else { return }
    dialog.retry()
    check("share: retry preserves original snapshot and URL", wait { dialog.phase == .ready } && dialog.url == key.publicURL &&
          dialog.sharedCount == 4 && key.publicID.count == 43 && key.token.count == 43 && !key.publicURL.absoluteString.contains(key.token),
          "same link after lost acknowledgement")
    dialog.copy()
    dialog.open()
    check("share: only the public URL reaches the browser and clipboard", copied == key.publicURL.absoluteString &&
          opened == key.publicURL && dialog.copied, "no browser or pasteboard used in test")
    dialog.confirmStop()
    dialog.cancelStop()
    check("share: cancel revocation", dialog.phase == .ready && marked, "link is unchanged")
    dialog.confirmStop()
    dialog.stop()
    check("share: failed revocation keeps owner", wait { dialog.phase == .failed } && marked && vault.saved[s.id] != nil && !closed, "retry still possible")
    dialog.retry()
    check("share: confirmed deletion clears only the credential", wait { closed } && !marked && vault.saved.isEmpty &&
          s.messages.last?.text == "Newer private question", "local conversation is untouched")
    dialog.create()
    check("share: stale actions do nothing", vault.saved.isEmpty, "closed dialog cannot republish")
    let empty = fixture()
    empty.messages = [.init(author: .notice, text: "Only a notice")]
    let none = ChatSharing(session: empty, vault: vault, remote: remote)
    none.begin()
    check("share: no public text", none.phase == .failed && !none.canRetry, "no empty snapshot")
    let huge = fixture()
    huge.messages = [.init(author: .you, text: String(repeating: "a", count: 2 * 1024 * 1024))]
    check("share: size limit", (try? ShareSnapshot(huge).encoded()) == nil, "never truncate chat text")
    let protected = fixture()
    app.sessions.append(protected)
    app.sharedChatIDs.insert(protected.id)
    app.delete(protected)
    check("share: deletion does not strand an active link", !protected.deleted && app.sessions.contains { $0 === protected }, "revoke before deletion")
    app.sharedChatIDs.remove(protected.id)
    app.sessions.removeAll { $0 === protected }
    app.banner = nil

    // Opt-in integration with a disposable local instance of share/server.mjs only.
    guard let address = env["PARITY_SHARE_LOOPBACK"] else { return }
    guard let local = ShareOwner.validOrigin(address), local.host == "127.0.0.1", local.port != nil else {
        check("share: loopback target", false, "expected http://127.0.0.1:PORT")
        return
    }
    let real = fixture()
    let interrupted = try! ShareOwner(origin: local)
    try! vault.save(interrupted, for: real.id)
    let pending = ChatSharing(session: real, origin: local, vault: vault, expectsOwner: true)
    pending.begin()
    check("share HTTP: app closed before POST", wait { pending.phase == .preview && vault.saved.isEmpty },
          "a never-published credential is retired before reusing the chat")
    pending.close()
    try! vault.save(interrupted, for: real.id)
    let lostReceipt = ChatSharing(session: real, origin: local, vault: vault, expectsOwner: true)
    lostReceipt.begin()
    check("share HTTP: recover revoked owner", wait { lostReceipt.phase == .preview && vault.saved.isEmpty },
          "a matching server tombstone confirms the old link is gone")
    lostReceipt.close()
    let create = ChatSharing(session: real, origin: local, vault: vault)
    create.begin()
    create.create()
    check("share HTTP: create", wait { create.phase == .ready || create.phase == .failed } && create.phase == .ready, create.failureMessage)
    guard let url = create.url, let owner = vault.saved[real.id] else { return }
    create.close()
    real.title = "Updated"
    real.messages.append(.init(author: .you, text: "Newer private question"))
    let manage = ChatSharing(session: real, origin: nil, vault: vault)
    manage.begin()
    check("share HTTP: reopen", wait { manage.phase == .ready } && manage.url == url && manage.sharedTitle == "Test order" &&
          manage.sharedCount == 4, "original stored origin, title and count")
    func page() -> (Int, String) {
        var result: (Int, String)?
        Task {
            if let (data, response) = try? await URLSession(configuration: .ephemeral).data(from: url),
               let status = (response as? HTTPURLResponse)?.statusCode {
                result = (status, String(decoding: data, as: UTF8.self))
            } else { result = (0, "") }
        }
        _ = wait { result != nil }
        return result ?? (0, "")
    }
    let (status, html) = page()
    check("share HTTP: reader", status == 200 && html.contains("Test order") && html.contains("Confirmed.") &&
          html.contains("Verified.") && !html.contains("Newer private") && !html.contains("hidden ") &&
          !html.contains("<script>") && !html.contains(owner.token) && html.contains("/assets/preview.png"),
          "actual rendered HTML matches preview and contains only generic link metadata")
    manage.confirmStop()
    manage.stop()
    check("share HTTP: revoke", wait { vault.saved[real.id] == nil } && manage.url == nil, "server confirmed deletion")
    let (gone, body) = page()
    check("share HTTP: previously copied URL stops working", gone == 404 && !body.contains("Test order"), "snapshot is gone")
    let second = ChatSharing(session: real, origin: local, vault: vault)
    second.begin()
    second.create()
    check("share HTTP: new share issues a different URL", wait { second.phase == .ready } && second.url != url &&
          second.sharedCount == 5 && page().0 == 404, "original link stays revoked")
    second.confirmStop()
    second.stop()
    check("share HTTP: cleanup", wait { vault.saved.isEmpty }, "test snapshots removed")
}
