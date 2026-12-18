import SwiftUI
import UniformTypeIdentifiers
import CoreText
import ImageIO

struct ChatExport {
    enum Format: String, CaseIterable { case markdown = "Markdown", pdf = "PDF" }
    var format = Format.markdown
    var modelNames = true
    var times = false
    var code = true
    var steps = false
    var images = false
    var fileNames = false
    var savedOnly = false

    func transcript(title: String, messages: [ChatMessage], bookmarks: Set<UUID>) -> String {
        let markdown = format == .markdown
        var entries = [(markdown ? "# " : "") + title]
        for m in messages where m.author != .notice && (!savedOnly || bookmarks.contains(m.id)) {
            let name = m.author == .you ? (m.checkIn == nil ? "You" : "Check-in") : modelNames ? m.modelName ?? m.speaker ?? "Assistant" : "Assistant"
            let stamp = times ? " · " + m.date.formatted(date: .abbreviated, time: .shortened) : ""
            var content = [(markdown ? "## " : "") + name + stamp]
            if !m.text.isEmpty { content.append(code ? m.text : Self.withoutCode(m.text)) }
            if let report = m.report {
                let lines = report.done + report.decided + report.asks
                for line in lines {
                    let text = code ? line.text : Self.withoutCode(line.text)
                    content.append((modelNames ? line.model + " · " : "") + text)
                }
            }
            if fileNames, Self.userAttached(m), let paths = m.files, !paths.isEmpty {
                content.append("Attachments · " + paths.map { URL(fileURLWithPath: $0).lastPathComponent }.joined(separator: ", "))
            }
            if steps {
                for step in m.steps ?? [] {
                    content.append("• " + step.title)
                    if step.kind == .command, let command = step.detail, !command.isEmpty { content.append(command) }
                }
            }
            entries.append(content.joined(separator: "\n\n"))
        }
        return entries.joined(separator: "\n\n") + "\n"
    }

    static func withoutCode(_ string: String) -> String {
        var fence: Character?
        var length = 0
        var result = [String]()
        for line in string.components(separatedBy: "\n") {
            let clean = line.trimmingCharacters(in: .whitespaces)
            if let mark = clean.first, mark == "\u{60}" || mark == "~" {
                let count = clean.prefix { $0 == mark }.count
                if count >= 3 {
                    if fence == nil {
                        fence = mark; length = count; result.append("[Code omitted]")
                    } else if fence == mark, count >= length, count == clean.count { fence = nil }
                    continue
                }
            }
            if fence == nil { result.append(line) }
        }
        return result.joined(separator: "\n")
    }

    // A question sent by another session is also stored as .you. Its files
    // weren't selected by the person exporting this chat.
    private static func userAttached(_ message: ChatMessage) -> Bool {
        message.author == .you && message.linked != true && message.checkIn == nil
    }

    func attachments(_ messages: [ChatMessage], bookmarks: Set<UUID>) -> [URL] {
        guard images else { return [] }
        var seen = Set<String>()
        var result = [URL]()
        for message in messages where Self.userAttached(message) && (!savedOnly || bookmarks.contains(message.id)) {
            for path in message.files ?? [] where path.hasPrefix("/") && seen.insert(path).inserted {
                let file = URL(fileURLWithPath: path, isDirectory: false)
                if Self.imageSource(file) != nil { result.append(file) }
            }
        }
        return result
    }

    // Launch Services can give ordinary extensions dynamic, unclassified UTIs
    // in an isolated app. Require ImageIO to identify the same format by content.
    private static let formats = [
        "png": "public.png", "jpg": "public.jpeg", "jpeg": "public.jpeg", "jpe": "public.jpeg",
        "gif": "com.compuserve.gif", "webp": "org.webmproject.webp", "bmp": "com.microsoft.bmp",
        "tiff": "public.tiff", "tif": "public.tiff", "heic": "public.heic", "heif": "public.heif",
        "avif": "public.avif"
    ]

    private static func imageSource(_ url: URL) -> CGImageSource? {
        let ext = url.pathExtension.lowercased()
        guard url.isFileURL, !ext.isEmpty else { return nil }
        let expected: String
        if let known = formats[ext] { expected = known }
        else if let type = UTType(filenameExtension: ext), type.conforms(to: .image), !type.isDynamic {
            expected = type.identifier
        } else { return nil }
        // URL resource values can remain cached after a file is replaced under the save panel.
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetType(source) as String? == expected, CGImageSourceGetCount(source) > 0,
              CGImageSourceCopyPropertiesAtIndex(source, 0, nil) != nil,
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { return nil }
        return source
    }

    private static func thumbnail(_ url: URL) throws -> CGImage {
        guard let source = imageSource(url),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 1600,
                kCGImageSourceCreateThumbnailWithTransform: true
              ] as CFDictionary) else { throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: url.lastPathComponent]) }
        return image
    }

    static func markdown(_ transcript: String, images: [URL]) throws -> Data {
        var data = Data(transcript.utf8)
        for (i, file) in images.enumerated() {
            let image = try thumbnail(file)
            let encoded = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(encoded, UTType.png.identifier as CFString, 1, nil)
            else { throw CocoaError(.fileWriteUnknown) }
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
            data.append(Data("\n![Attachment \(i + 1)](data:image/png;base64,".utf8))
            data.append((encoded as Data).base64EncodedData())
            data.append(Data(")\n".utf8))
        }
        return data
    }

    static func pdf(_ transcript: String, images: [URL] = []) throws -> Data {
        let data = NSMutableData()
        var bounds = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let consumer = CGDataConsumer(data: data),
              let context = CGContext(consumer: consumer, mediaBox: &bounds, nil) else { throw CocoaError(.fileWriteUnknown) }
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 3
        let text = NSAttributedString(string: transcript, attributes: [.font: NSFont.systemFont(ofSize: 12), .paragraphStyle: style])
        let setter = CTFramesetterCreateWithAttributedString(text)
        let path = CGPath(rect: bounds.insetBy(dx: 50, dy: 50), transform: nil)
        var offset = 0
        while offset < text.length {
            let frame = CTFramesetterCreateFrame(setter, CFRange(location: offset, length: 0), path, nil)
            let written = CTFrameGetVisibleStringRange(frame).length
            guard written > 0 else { throw CocoaError(.fileWriteUnknown) }
            context.beginPDFPage(nil)
            context.textMatrix = .identity
            CTFrameDraw(frame, context)
            context.endPDFPage()
            offset += written
        }
        for file in images {
            let image = try thumbnail(file)
            let w = CGFloat(image.width), h = CGFloat(image.height)
            let scale = min((bounds.width - 100) / w, (bounds.height - 100) / h, 1)
            let area = CGRect(x: bounds.midX - w * scale / 2, y: bounds.midY - h * scale / 2, width: w * scale, height: h * scale)
            context.beginPDFPage(nil)
            context.draw(image, in: area)
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }
}

struct ExportConversation: View {
    let session: Session
    @StateObject private var options = Box(ChatExport())
    @StateObject private var preview = Box(false)
    @StateObject private var issue = Box<String?>(nil)
    @StateObject private var busy = Box(false)

    var body: some View {
        let images = options.value.attachments(session.messages, bookmarks: session.bookmarks)
        let transcript = options.value.transcript(title: session.title, messages: session.messages, bookmarks: session.bookmarks)
        VStack(alignment: .leading, spacing: 14) {
            Text("Export conversation").font(Fonts.title)
            Text(session.title + "  ·  " + String(session.messages.count) + " messages")
                .font(Fonts.small).foregroundStyle(Palette.text2).lineLimit(1)
            if preview.value {
                ScrollView {
                    Text(verbatim: transcript).font(Fonts.small).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }.padding(12).frame(height: 286).background(Palette.bg, in: RoundedRectangle(cornerRadius: 10))
            } else {
                ChoiceTabs(options: ChatExport.Format.allCases.map { ($0 == .markdown ? "Markdown (.md)" : $0.rawValue, $0) }, selected: options.value.format) {
                    options.value.format = $0
                }
                VStack(spacing: 0) {
                    option("Model names", $options.value.modelNames)
                    option("Timestamps", $options.value.times)
                    option("Code blocks", $options.value.code)
                    option("Tool activity and commands", $options.value.steps)
                    option("Attached images", $options.value.images)
                    option("Attachment names", $options.value.fileNames)
                    if !session.bookmarks.isEmpty { option("Bookmarks only", $options.value.savedOnly) }
                }
                if options.value.images {
                    Text(images.isEmpty ? "No attached images" : "\(images.count) attached · " + images.map(\.lastPathComponent).joined(separator: ", "))
                        .lineLimit(1).font(Fonts.small).foregroundStyle(Palette.text2)
                }
            }
            Text("Check the preview for private details before sharing.").font(Fonts.small).foregroundStyle(Palette.text2)
            if let message = issue.value { Text(message).font(Fonts.small).foregroundStyle(Palette.amber) }
            HStack {
                Button(preview.value ? "Back" : "Preview") { preview.value.toggle() }.buttonStyle(QuietActionStyle())
                Spacer()
                SecondaryButton(label: "Cancel") { Workspace.shared.sheet = nil }
                PrimaryButton(label: busy.value ? "Saving…" : "Save…") { save(transcript, images: images) }.disabled(busy.value)
            }
        }
    }

    private func option(_ title: String, _ value: Binding<Bool>) -> some View {
        HStack {
            Text(title).font(Fonts.panel)
            Spacer()
            Switch(on: value).accessibilityLabel(title)
        }.frame(height: 32)
    }

    private func save(_ transcript: String, images: [URL]) {
        let panel = NSSavePanel()
        let pdf = options.value.format == .pdf
        let name = session.title.components(separatedBy: CharacterSet(charactersIn: "/:\n")).joined(separator: " ")
        panel.nameFieldStringValue = String(name.prefix(55)) + (pdf ? ".pdf" : ".md")
        panel.allowedContentTypes = [pdf ? .pdf : UTType(filenameExtension: "md") ?? .plainText]
        panel.begin { result in
            guard result == .OK, let url = panel.url else { return }
            busy.value = true
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let data = try pdf ? ChatExport.pdf(transcript, images: images) : ChatExport.markdown(transcript, images: images)
                    try data.write(to: url, options: .atomic)
                    DispatchQueue.main.async {
                        busy.value = false
                        if Workspace.shared.sheet == .export(session.id) { Workspace.shared.sheet = nil }
                    }
                } catch {
                    DispatchQueue.main.async { busy.value = false; issue.value = error.localizedDescription }
                }
            }
        }
    }
}
