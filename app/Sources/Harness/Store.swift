import SwiftUI

/// Every file Meldryn keeps goes through here: written whole or not at all, read back to check, tried again
/// when the disk says no, with an earlier copy kept. What can't be saved is said, never dropped.
@Observable
final class Store {
    static let shared = Store()
    /// What you should know about saving; nil when all is well.
    private(set) var problem: String?
    /// A file that couldn't be read when Meldryn opened, and what was done about it.
    var recovered: String?

    /// Newest unsaved contents by file. Only touched on the save queue.
    @ObservationIgnored private var waiting: [URL: Data] = [:]
    @ObservationIgnored private var retrying = false
    private static var queue: DispatchQueue { AppModel.saveQueue }

    static let backupEvery: TimeInterval = 600

    /// Saves on the queue, in order. Turning a long chat into data happens there too.
    func save<T: Encodable>(_ value: T, to url: URL, backup: Bool = true) {
        Self.queue.async { [self] in
            do { put(try JSONEncoder().encode(value), to: url, backup: backup) }
            catch { say("“\(url.lastPathComponent)” couldn’t be prepared for saving: \(error.localizedDescription)") }
        }
    }

    func remove(_ url: URL, includingDamaged: Bool = false) {
        Self.queue.async { [self] in
            let backup = Self.backup(of: url)
            var files = [url, backup, backup.appendingPathExtension("new")]
            var failed = false
            if includingDamaged {
                let damaged = url.deletingLastPathComponent().appendingPathComponent("Damaged")
                do {
                    let entries = try FileManager.default.contentsOfDirectory(at: damaged, includingPropertiesForKeys: nil)
                    files += entries.filter {
                        let parts = $0.lastPathComponent.split(separator: "-", maxSplits: 1)
                        return parts.count == 2 && Int(parts[0]) != nil && parts[1] == url.lastPathComponent
                    }
                } catch let error as CocoaError {
                    failed = error.code != .fileReadNoSuchFile && error.code != .fileNoSuchFile
                } catch { failed = true }
            }
            for file in files {
                waiting[file] = nil
                if unlink(file.path) != 0 && errno != ENOENT { failed = true }
            }
            if failed {
                DispatchQueue.main.async { [self] in
                    recovered = "Meldryn couldn’t delete every copy of “\(url.lastPathComponent)”. Check your storage permissions."
                }
            }
        }
    }

    /// Anything still unsaved gets one more go. Called before quitting, so it waits.
    @discardableResult
    func flush() -> Bool { Self.queue.sync { tryWaiting() } }

    private func put(_ data: Data, to url: URL, backup: Bool) {
        for pause in [0, 0.15, 0.6] {
            if pause > 0 { Thread.sleep(forTimeInterval: pause) }
            if Self.write(data, to: url, backup: backup) == nil {
                waiting[url] = nil
                if waiting.isEmpty { say(nil) }
                return
            }
        }
        waiting[url] = data
        say(Self.write(data, to: url, backup: backup).map { "Meldryn can’t save right now: \($0). It keeps trying; don’t quit until this goes away." })
        retryLater()
    }

    private func retryLater() {
        guard !retrying else { return }
        retrying = true
        Self.queue.asyncAfter(deadline: .now() + 10) { [self] in
            retrying = false
            if !tryWaiting() { retryLater() }
        }
    }

    private func tryWaiting() -> Bool {
        for (url, data) in waiting where Self.write(data, to: url, backup: true) == nil { waiting[url] = nil }
        if waiting.isEmpty { say(nil) }
        return waiting.isEmpty
    }

    private func say(_ text: String?) {
        DispatchQueue.main.async { [self] in if problem != text { problem = text } }
    }

    /// Nil when the file on disk is exactly `data`; otherwise why not, in words.
    private static func write(_ data: Data, to url: URL, backup keep: Bool) -> String? {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if keep { keepCopy(of: url) }
            try data.write(to: url, options: .atomic)
            return try Data(contentsOf: url) == data ? nil : "the file didn’t read back the same"
        } catch {
            let e = error as NSError, under = e.userInfo[NSUnderlyingErrorKey] as? NSError
            if e.code == NSFileWriteOutOfSpaceError || under?.code == Int(ENOSPC) { return "the disk is full" }
            return e.localizedDescription.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        }
    }

    // MARK: Earlier copies

    static func backup(of url: URL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent("Backups").appendingPathComponent(url.lastPathComponent)
    }

    /// The file as it is now, set aside before it's replaced, at most every 10 minutes.
    private static func keepCopy(of url: URL) {
        let fm = FileManager.default, copy = backup(of: url)
        guard fm.fileExists(atPath: url.path) else { return }
        let last = (try? fm.attributesOfItem(atPath: copy.path))?[.creationDate] as? Date
        if let last, Date().timeIntervalSince(last) < backupEvery { return }
        try? fm.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fresh = copy.appendingPathExtension("new")
        try? fm.removeItem(at: fresh)
        guard (try? fm.copyItem(at: url, to: fresh)) != nil else { return }
        try? fm.setAttributes([.creationDate: Date()], ofItemAtPath: fresh.path)
        _ = try? fm.replaceItemAt(copy, withItemAt: fresh)
    }

    /// Reads a file. One that's damaged is set aside, never written over, and its earlier copy is used.
    func read<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return nil }
        // Not readable just now isn't the same as damaged: leave it exactly where it is.
        guard let data = try? Data(contentsOf: url) else {
            recovered = "“\(url.lastPathComponent)” couldn’t be opened. It’s still where it was; reopen Meldryn to try again."
            return nil
        }
        if let v = try? JSONDecoder().decode(type, from: data) { return v }
        let aside = url.deletingLastPathComponent().appendingPathComponent("Damaged")
        try? fm.createDirectory(at: aside, withIntermediateDirectories: true)
        let kept = aside.appendingPathComponent("\(Int(Date().timeIntervalSince1970))-\(url.lastPathComponent)")
        try? fm.moveItem(at: url, to: kept)
        let copy = Self.backup(of: url)
        if let d = try? Data(contentsOf: copy), let v = try? JSONDecoder().decode(type, from: d) {
            let when = ((try? fm.attributesOfItem(atPath: copy.path))?[.creationDate] as? Date)?.formatted(date: .abbreviated, time: .shortened) ?? "earlier"
            try? fm.copyItem(at: copy, to: url)
            recovered = "A saved file was damaged, so Meldryn went back to its copy from \(when). The damaged one is kept."
            return v
        }
        recovered = "A saved file was damaged and has no earlier copy. It’s kept at \(kept.path)."
        return nil
    }
}

/// Along the bottom of the window, only when something needs saying about your files.
struct StoreBanner: View {
    private var store: Store { .shared }
    var body: some View {
        if let text = store.problem ?? store.recovered {
            HStack(spacing: 8) {
                Image(systemName: store.problem != nil ? "exclamationmark.triangle" : "clock.arrow.circlepath").font(.system(size: 12, weight: .medium))
                    .foregroundStyle(store.problem != nil ? Palette.red : Palette.amber)
                Text(text).font(Fonts.small).foregroundStyle(Palette.text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                if store.problem == nil {
                    Button { store.recovered = nil } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)).foregroundStyle(Palette.text3).frame(width: 20, height: 20).contentShape(Rectangle()) }
                        .buttonStyle(.plain).accessibilityLabel("Dismiss")
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(Palette.surface2, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.borderStrong))
            .frame(maxWidth: 560).padding(.top, 64)
        }
    }
}
