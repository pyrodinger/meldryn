import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// File paths in replies ("src/api/client.ts:42", `Chat.swift`) as links that open the file in
/// your editor at that line.
enum PathLink {
    static let scheme = "harness-file"

    /// path, optional :line and :column. A code span may be a bare file name; plain text needs a folder in it.
    private static let codePath = try! NSRegularExpression(pattern: #"^~?[\w./@+-]*[\w-]\.[A-Za-z][A-Za-z0-9]{0,7}(?::(\d+))?(?::\d+)?$"#)
    private static let textPath = try! NSRegularExpression(pattern: #"(?<![\w/:.@-])(?:~|\.{1,2})?/?(?:[\w.@+-]+/)+[\w.@+-]*[\w-]\.[A-Za-z][A-Za-z0-9]{0,7}(?::\d+(?::\d+)?)?(?![\w/])"#)

    /// Adds links to the paths in a styled line. Leaves real links and web addresses alone.
    static func mark(_ a: inout AttributedString) {
        var spans: [(Range<AttributedString.Index>, String)] = []
        for run in a.runs where run.link == nil {
            let text = String(a[run.range].characters)
            if run.inlinePresentationIntent?.contains(.code) == true {
                let t = text.trimmingCharacters(in: .whitespaces)
                if codePath.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil, !t.contains("://") { spans.append((run.range, t)) }
                continue
            }
            for m in textPath.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let r = Range(m.range, in: text) else { continue }
                let before = text[..<r.lowerBound]
                if before.hasSuffix("://") || before.hasSuffix("www.") { continue }
                let lo = text.distance(from: text.startIndex, to: r.lowerBound), len = text.distance(from: r.lowerBound, to: r.upperBound)
                let start = a.characters.index(run.range.lowerBound, offsetBy: lo), end = a.characters.index(start, offsetBy: len)
                spans.append((start..<end, String(text[r])))
            }
        }
        for (range, path) in spans {
            var c = URLComponents(); c.scheme = scheme; c.host = "open"; c.queryItems = [URLQueryItem(name: "p", value: path)]
            if let url = c.url { a[range].link = url }
        }
    }

    /// A path as it is on disk. Models often write it web-style ("Application%20Support").
    static func real(_ path: String) -> String {
        guard path.hasPrefix("/") || path.hasPrefix("~") else { return path }   // a web address stays as it is
        let p = (path as NSString).expandingTildeInPath
        guard !FileManager.default.fileExists(atPath: p), let plain = p.removingPercentEncoding else { return p }
        return plain
    }

    /// "[Preview](/My Folder/a.png)": Markdown needs the spaces encoded to see a link.
    private static let spacedLink = try! NSRegularExpression(pattern: #"(?<=\]\()[/~][^()<>\n"]* [^()<>\n"]*(?=\))"#)
    static func spaced(_ s: String) -> String {
        guard s.contains("](/") || s.contains("](~") else { return s }
        var out = s
        for m in spacedLink.matches(in: s, range: NSRange(s.startIndex..., in: s)).reversed() {
            guard let r = Range(m.range, in: out) else { continue }
            out.replaceSubrange(r, with: out[r].replacingOccurrences(of: " ", with: "%20"))
        }
        return out
    }

    /// Links a model wrote to a file on this Mac open like any other path here.
    static func adopt(_ a: inout AttributedString) {
        for (link, range) in a.runs[\.link] {
            guard let link, link.scheme == nil || link.isFileURL,
                  link.host == nil || link.host == "" || (link.isFileURL && link.host == "localhost") else { continue }
            let path = link.isFileURL ? link.path : link.relativeString
            guard path.hasPrefix("/") || path.hasPrefix("~") || VideoPreview.extensions.contains(link.pathExtension.lowercased()) else { continue }
            a[range].link = url(path.hasPrefix("/") ? real(path) : real(path.removingPercentEncoding ?? path))
        }
    }

    static func url(_ path: String) -> URL {
        var c = URLComponents(); c.scheme = scheme; c.host = "open"; c.queryItems = [URLQueryItem(name: "p", value: path)]
        return c.url!
    }

    /// Opens the path (relative to the chat's folder unless it starts with / or ~) at its line.
    static func open(_ url: URL, in folder: URL) {
        guard let raw = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "p" })?.value else { return }
        var parts = raw.split(separator: ":").map(String.init)
        var line: Int?
        while parts.count > 1, let n = Int(parts.last!) { line = n; parts.removeLast() }   // keep the first number: the line
        let p = parts.joined(separator: ":")
        let expanded = (p as NSString).expandingTildeInPath
        var file = expanded.hasPrefix("/") ? URL(fileURLWithPath: expanded) : folder.appendingPathComponent(p)
        if !FileManager.default.fileExists(atPath: file.path) {
            if VideoPreview.supports(file), p.contains("/") { NSSound.beep(); return }
            // A bare name: look for it in the folder.
            if let found = find((p as NSString).lastPathComponent, in: folder) { file = found } else { NSSound.beep(); return }
        }
        if VideoPreview.supports(file) { VideoPreview.show(file); return }
        if PictureViewer.shows(file) { PictureViewer.shared.open(file); return }
        // Films and PDFs aren't for a code editor.
        if let type = UTType(filenameExtension: file.pathExtension), type.conforms(to: .image) || type.conforms(to: .audiovisualContent) || type.conforms(to: .pdf) {
            NSWorkspace.shared.open(file); return
        }
        // An editor that takes file:line from the command line, else the file's default app.
        for (cli, args) in editors {
            if let exe = which(cli) {
                let pr = Process(); pr.executableURL = exe; pr.arguments = args(file.path, line)
                if (try? pr.run()) != nil { return }
            }
        }
        NSWorkspace.shared.open(file)
    }

    private static func at(_ path: String, _ line: Int?) -> String { line.map { "\(path):\($0)" } ?? path }
    private static let editors: [(String, (String, Int?) -> [String])] = [
        ("cursor", { ["-g", at($0, $1)] }),
        ("code", { ["-g", at($0, $1)] }),
        ("zed", { [at($0, $1)] }),
    ]

    private static func which(_ name: String) -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        for dir in ["/usr/local/bin", "/opt/homebrew/bin", "\(home)/.local/bin", "\(home)/bin"] {
            let p = "\(dir)/\(name)"
            if FileManager.default.isExecutableFile(atPath: p) { return URL(fileURLWithPath: p) }
        }
        return nil
    }

    private static func find(_ name: String, in folder: URL) -> URL? {
        let skip: Set<String> = ["node_modules", ".git", "build", ".build", "dist", "Pods", ".next"]
        guard let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil) else { return nil }
        var seen = 0
        for case let u as URL in e {
            seen += 1
            if seen > 20000 { return nil }
            if skip.contains(u.lastPathComponent) { e.skipDescendants(); continue }
            if u.lastPathComponent == name { return u }
        }
        return nil
    }
}
