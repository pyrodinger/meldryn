import AppKit
import Observation

/// Keep a durable marker outside preferences and session records. Branching or
/// rewinding a chat must neither copy an existing link nor lose access to it.
struct ShareIndex {
    private let directory: URL

    init(support: URL) { directory = support.appendingPathComponent("SharedLinks") }

    var ids: Set<UUID> {
        Set(((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).compactMap(UUID.init(uuidString:)))
    }

    func mark(_ id: UUID, active: Bool) throws {
        let file = directory.appendingPathComponent(id.uuidString)
        do {
            if active {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try Data().write(to: file, options: .atomic)
            } else if FileManager.default.fileExists(atPath: file.path) {
                try FileManager.default.removeItem(at: file)
            }
        } catch { throw ShareError.index }
    }
}

@MainActor @Observable
final class ChatSharing {
    enum Phase { case preview, creating, ready, confirming, revoking, checking, failed }
    private enum Operation { case check, create, revoke }
    private var operation: Operation = .check
    private var beforeConfirmation = Phase.ready
    private var owner: ShareOwner?
    private var resetCopy: Task<Void, Never>?
    private let id: UUID
    private let origin: URL?
    private let vault: ShareVault
    private let remote: ShareRemote
    private let mark: (Bool) throws -> Void
    private var expectsOwner: Bool
    private let dismiss: () -> Void
    private let clipboard: (String) -> Bool
    private let browser: (URL) -> Void
    private var dismissed = false

    let snapshot: ShareSnapshot
    var phase: Phase = .preview
    var url: URL?
    var sharedTitle = ""
    var sharedCount = 0
    var copied = false
    var failureTitle = ""
    var failureMessage = ""
    var canRetry = false
    var canStop: Bool { owner != nil && operation != .revoke }

    init(session: Session, origin: URL? = ShareOwner.configuredOrigin,
         vault: ShareVault = KeychainShareVault(), remote: ShareRemote = ShareService(),
         clipboard: @escaping (String) -> Bool = {
             NSPasteboard.general.clearContents()
             return NSPasteboard.general.setString($0, forType: .string)
         }, browser: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) },
         expectsOwner: Bool = false, mark: @escaping (Bool) throws -> Void = { _ in }, dismiss: @escaping () -> Void = {}) {
        id = session.id
        snapshot = ShareSnapshot(session)
        self.origin = origin
        self.vault = vault
        self.remote = remote
        self.mark = mark
        self.expectsOwner = expectsOwner
        self.dismiss = dismiss
        self.clipboard = clipboard
        self.browser = browser
    }

    func begin() {
        guard !dismissed, phase == .preview else { return }
        do {
            owner = try vault.read(id)
            if let owner {
                try mark(true)
                phase = .checking
                operation = .check
                Task { await check(owner) }
            } else {
                guard !expectsOwner else { throw ShareError.missingKey }
                if snapshot.messages.isEmpty { fail(ShareError.empty) }
            }
        } catch { fail(error) }
    }

    private func check(_ owner: ShareOwner) async {
        do {
            if let info = try await remote.current(owner) {
                show(info, owner)
            } else {
                // A POST may still be in flight after a timeout. Tombstone its token
                // before allowing a fresh preview so late writes cannot orphan a URL.
                try await remote.revoke(owner)
                try forget()
                phase = .preview
                if snapshot.messages.isEmpty { fail(ShareError.empty) }
            }
        } catch { handle(error) }
    }

    func create() {
        guard !dismissed, phase == .preview else { return }
        operation = .create
        phase = .creating
        do {
            let data = try snapshot.encoded()
            let key: ShareOwner
            if let owner {
                key = owner
            } else {
                guard let origin else { throw ShareError.configuration }
                key = try ShareOwner(origin: origin)
                // Never upload unless the credential for stopping the link is durable.
                try vault.save(key, for: id)
                owner = key
            }
            try mark(true)
            Task {
                do {
                    let info = try await remote.create(key, data: data)
                    guard info.title == snapshot.title, info.count == snapshot.messages.count else {
                        throw ShareError.unavailable
                    }
                    show(info, key)
                } catch ShareError.conflict {
                    operation = .check
                    phase = .checking
                    await check(key)
                } catch { handle(error) }
            }
        } catch { fail(error) }
    }

    private func show(_ info: ShareInfo, _ key: ShareOwner) {
        url = key.publicURL
        sharedTitle = info.title
        sharedCount = info.count
        phase = .ready
    }

    func close() {
        guard !dismissed, [.ready, .preview, .failed].contains(phase) else { return }
        dismissed = true
        resetCopy?.cancel()
        dismiss()
    }

    func copy() {
        guard !dismissed, phase == .ready, let url else { return }
        copied = clipboard(url.absoluteString)
        resetCopy?.cancel()
        resetCopy = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { self?.copied = false }
        }
    }

    func open() {
        if !dismissed, phase == .ready, let url { browser(url) }
    }

    func confirmStop() {
        guard !dismissed, phase == .ready || (phase == .failed && canStop) else { return }
        beforeConfirmation = phase
        phase = .confirming
    }

    func cancelStop() {
        if phase == .confirming { phase = beforeConfirmation }
    }

    func stop() {
        guard !dismissed, phase == .confirming, let owner else { return }
        operation = .revoke
        phase = .revoking
        Task {
            do {
                try await remote.revoke(owner)
                try forget()
                phase = .preview
                close()
            } catch { handle(error) }
        }
    }

    private func forget() throws {
        try mark(false)
        try vault.remove(id)
        expectsOwner = false
        owner = nil
        url = nil
        copied = false
    }

    func retry() {
        guard !dismissed, phase == .failed, canRetry else { return }
        phase = .preview
        switch operation {
        case .check: begin()
        case .create: create()
        case .revoke: phase = .confirming; stop()
        }
    }

    private func handle(_ error: Error) {
        if case ShareError.revoked = error {
            do {
                try forget()
                phase = .preview
                if operation == .revoke { close() }
                else if snapshot.messages.isEmpty { fail(ShareError.empty) }
            } catch { fail(error) }
        } else { fail(error) }
    }

    private func fail(_ error: Error) {
        phase = .failed
        canRetry = false
        failureTitle = "Couldn’t share this chat"
        switch error {
        case ShareError.configuration:
            failureTitle = "Sharing isn’t configured"
            failureMessage = "This build needs a link service. Your chat is still private."
        case ShareError.storage:
            failureTitle = "Can’t access the link in Keychain"
            failureMessage = "Unlock your Mac’s Keychain and try again."
            canRetry = true
        case ShareError.missingKey:
            failureTitle = "Link key missing"
            failureMessage = "This link may still work. Restore the original Keychain on this Mac to manage it."
            canRetry = true
        case ShareError.index:
            failureTitle = "Can’t update shared links"
            failureMessage = "Check that Meldryn can save files on this Mac and try again."
            canRetry = true
        case ShareError.empty:
            failureTitle = "No messages to share"
            failureMessage = "Only chat text can be shared. Attachments and tool activity stay private."
        case ShareError.size:
            failureMessage = "This chat is too large for a link. You can export it from the chat menu."
        case ShareError.invalid:
            failureMessage = "The service couldn’t accept this chat. Check its title and message text."
        default:
            canRetry = true
            switch operation {
            case .check:
                failureTitle = "Couldn’t check this link"
                failureMessage = "The link may still be active. Check your connection and try again."
            case .create:
                failureTitle = "Couldn’t confirm the link"
                failureMessage = "The link may already exist. Trying again won’t create a second link."
            case .revoke:
                failureTitle = "Couldn’t confirm removal"
                failureMessage = "The link may still work. Check your connection and try again."
            }
            if case ShareError.throttled = error { failureMessage = "Too many requests. Try again in a minute." }
        }
    }
}

extension AppModel {
    @MainActor func shareChat(_ session: Session) {
        guard chatSharing == nil, !session.deleted else { return }
        let id = session.id
        let index = ShareIndex(support: dir.deletingLastPathComponent())
        let dialog = ChatSharing(session: session, expectsOwner: sharedChatIDs.contains(id), mark: { [weak self] active in
            guard let self, self.sharedChatIDs.contains(id) != active else { return }
            try index.mark(id, active: active)
            if active { self.sharedChatIDs.insert(id) } else { self.sharedChatIDs.remove(id) }
        }, dismiss: { [weak self] in self?.chatSharing = nil })
        chatSharing = dialog
        dialog.begin()
    }
}
