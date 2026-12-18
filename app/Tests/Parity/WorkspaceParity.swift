import Foundation
import CoreGraphics
import ImageIO

func workspaceParity() {
    let a = UUID(), b = UUID(), c = UUID()
    let project = ChatProject(title: "Project", collapsed: true)
    var index = WorkspaceIndex(projects: [project])
    index.move(a, to: project.id)
    index.move(b, to: project.id)
    index.move(b, to: nil)
    check("workspace: moving a chat only changes its project", index.membership == [a: project.id] && !index.projects[0].collapsed, "")
    index.select(a); index.select(b); index.select(a)
    check("workspace: recent chats are distinct and ignore deleted chats",
          index.order([a, c], using: index.recent) == [a, c] && index.recent == [a, b], "")
    index.reorder(c, before: b, visible: [a, b, c])
    index.reorder(a, before: nil, visible: [a, b, c])
    check("workspace: pin order persists and covers new pins", index.pins == [c, b, a], "")
    index.removeProject(project.id)
    check("workspace: removing a project preserves chats and pins",
          index.membership.isEmpty && index.recent == [a, b] && index.pins == [c, b, a], "")
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var mute = ChatAlerts(until: now.addingTimeInterval(10))
    check("workspace: mute exceptions and expiration",
          mute.permits(.request, at: now) && mute.permits(.failure, at: now) &&
          !mute.permits(.schedule, at: now) && !mute.permits(.completion, at: now) &&
          mute.permits(.completion, at: now.addingTimeInterval(10)), "")
    mute.requests = false
    check("workspace: exceptions can be disabled", !mute.permits(.request, at: now), "")
    check("workspace: search finds accented words and includes matching passage",
          SearchScope.excerpt(String(repeating: "word ", count: 120) + "CAFÉ", matching: "cafe")?.contains("CAFÉ") == true &&
          SearchScope.excerpt("Unrelated", matching: "other") == nil, "")

    let opening = ChatMessage(author: .you, text: "Question", files: ["/example/private/new.png"])
    let reply = ChatMessage(author: .claude, text: "Reply\n~~~\nexample\n~~~", modelName: "Sample",
                            steps: [Step(id: "tool", kind: .command, tool: "test", title: "Step title", output: "Private output")],
                            thinking: "Private thought")
    let messages = [opening, reply]
    var export = ChatExport()
    let plain = export.transcript(title: "Test", messages: messages, bookmarks: [])
    check("workspace: export leaves out internal details and attachment paths",
          plain.contains("Question") && plain.contains("Sample") && !plain.contains("Private") && !plain.contains("new.png") && !plain.contains("Step title"), "")
    check("workspace: no image reads without opt-in", export.attachments(messages, bookmarks: []).isEmpty, "")
    do { try attachmentParity() }
    catch { check("workspace: image export fixtures", false, error.localizedDescription) }
    let fence = String(repeating: "\u{60}", count: 3)
    let snippet = ChatMessage(author: .claude, text: fence + "swift\nlet x = 4\n" + fence, modelName: "Model")
    let files = ChatFile.collect([opening, snippet], in: URL(fileURLWithPath: "/tmp", isDirectory: true))
    check("workspace: files and code retain correct jump targets",
          files.first?.code == "let x = 4" && files.first?.message == snippet.id && files.last?.message == opening.id, "")
    check("workspace: unavailable usage differs from exhausted allowance", UsagePanel.tightest(Usage()) == nil &&
          UsagePanel.tightest(Usage(fiveHour: 1, weekly: 0.5))?.0 == 0, "")
    export.savedOnly = true; export.code = false; export.modelNames = false; export.steps = true
    let subset = export.transcript(title: "Test", messages: messages, bookmarks: [reply.id])
    check("workspace: export respects choices", subset.contains("Reply") && !subset.contains("example") &&
          !subset.contains("Sample") && !subset.contains("Question") && subset.contains("Step title") && !subset.contains("Private"), "")
    if let pdf = try? ChatExport.pdf(String(repeating: "Long chat ✓\n", count: 240)),
       let data = CGDataProvider(data: pdf as CFData), let doc = CGPDFDocument(data) {
        check("workspace: long PDF has multiple pages", doc.numberOfPages > 1, "")
    } else { check("workspace: PDF generation", false, "") }

    let link = ScheduledTask.reminder(title: "Link", session: a, message: b, at: now)
    check("workspace: message reminders cannot launch a model", link.isReminder && link.prompt == nil && link.chat == nil &&
          link.reminderChat == a && link.reminderMessage == b && link.repeats == .once, "")
    var task = ScheduledTask(title: "Task", prompt: "Test", next: now, repeats: .hourly, model: "test")
    task.on = false
    var edits = task
    edits.title = "Renamed"; edits.repeats = .every15
    task.apply(edits, original: task)
    check("workspace: editing a paused task preserves pause", !task.on && task.title == "Renamed" && task.repeats == .every15, "")
    task.resume(at: now.addingTimeInterval(-60))
    task.snoozedUntil = now.addingTimeInterval(2100)
    check("workspace: snooze delays one occurrence", task.effectiveNext == now.addingTimeInterval(2100) && task.next == now, "")
    let original = task
    task.record(ScheduleRun(date: task.effectiveNext, session: a, message: b, result: .finished))
    task.apply(original, original: original)
    check("workspace: snooze preserves cadence and editor preserves run history", task.effectiveNext == now.addingTimeInterval(2700) &&
          task.snoozedUntil == nil && task.history?.first?.message == b && task.on, "")
    if let data = try? JSONEncoder().encode([link, task]),
       let restored = try? JSONDecoder().decode([ScheduledTask].self, from: data) {
        check("workspace: schedules round-trip with links and history", restored == [link, task], "")
    } else { check("workspace: schedules round-trip with links and history", false, "") }
}

private func attachmentParity() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    guard let context = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
          let image = context.makeImage() else { throw CocoaError(.fileWriteUnknown) }
    func fixture(_ name: String, _ type: String = "public.png") throws -> URL {
        let url = dir.appendingPathComponent(name)
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
        return url
    }
    let png = try fixture("new.png"), other = try fixture("model.png")
    let opening = ChatMessage(author: .you, text: "Photo", files: [png.path, png.path])
    let forged = ChatMessage(author: .claude, text: "Answer", files: [other.path])
    let linked = ChatMessage(author: .you, text: "Linked", files: [other.path], linked: true)
    let scheduled = ChatMessage(author: .you, text: "Check", files: [other.path], checkIn: UUID())
    let chat = [opening, forged, linked, scheduled]
    var export = ChatExport()
    export.images = true
    export.fileNames = true
    let eligible = export.attachments(chat, bookmarks: [])
    let transcript = export.transcript(title: "Test", messages: chat, bookmarks: [])
    check("workspace: only user attachments are eligible for export",
          eligible.map(\.lastPathComponent) == ["new.png"] && !transcript.contains("model.png"), "")
    let md = try ChatExport.markdown(transcript, images: eligible)
    let pdf = try ChatExport.pdf(transcript, images: eligible)
    let pages = CGDataProvider(data: pdf as CFData).flatMap { CGPDFDocument($0) }?.numberOfPages
    check("workspace: export embeds exactly one user image in Markdown and PDF",
          String(decoding: md, as: UTF8.self).components(separatedBy: "data:image/png;base64,").count == 2 && pages == 2, "")
    let common = try [fixture("test.JPG", "public.jpeg"), fixture("test.gif", "com.compuserve.gif"),
                      fixture("test.tiff", "public.tiff")]
    let pictures = ChatMessage(author: .you, text: "", files: common.map(\.path))
    check("workspace: common image formats work without Launch Services",
          export.attachments([pictures], bookmarks: []).map(\.path) == common.map(\.path), "")
    let fake = dir.appendingPathComponent("fake.png"), alias = dir.appendingPathComponent("alias.png")
    try Data("invalid".utf8).write(to: fake)
    try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: other)
    let bad = try [fixture("no-extension"), fixture("actually.png.jpg"), fixture("hidden.txt"), fake, alias,
                   dir.appendingPathComponent("missing.png")]
    let rejected = ChatMessage(author: .you, text: "", files: bad.map(\.path) + ["relative.png"])
    check("workspace: reject misleading, missing, malformed and indirect files",
          export.attachments([rejected], bookmarks: []).isEmpty, "")
    export.savedOnly = true
    check("workspace: bookmarks cannot admit model output or unselected attachments",
          export.attachments(chat, bookmarks: [forged.id, linked.id]).isEmpty, "")
    try FileManager.default.removeItem(at: png)
    try FileManager.default.createSymbolicLink(at: png, withDestinationURL: other)
    check("workspace: revalidate previews when writing", (try? ChatExport.markdown("", images: eligible)) == nil, "")
}
