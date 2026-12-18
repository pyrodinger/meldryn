import AppKit

/// Pictures a command made, or a reply only linked, count too: if they're from this work and aren't scratch.
@MainActor func pictures(work: URL, check: @escaping (String, Bool, String) -> Void) {
    let dir = work.appendingPathComponent("made by work"), began = Date().addingTimeInterval(-60)
    func png(_ name: String, _ shade: CGFloat, side: Int = 200, old: Bool = false) -> String {
        let u = dir.appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        for x in 0..<side { r.setColor(NSColor(deviceRed: shade, green: 0.5, blue: 0.5, alpha: 1), atX: x, y: x) }
        try? r.representation(using: .png, properties: [:])!.write(to: u)
        if old { try? FileManager.default.setAttributes([.creationDate: Date.distantPast, .modificationDate: Date(timeIntervalSince1970: 1e9)], ofItemAtPath: u.path) }
        return u.standardizedFileURL.path
    }
    func ran(_ cmd: String, _ out: String = "", failed: Bool = false) -> ChatMessage {
        var m = ChatMessage(author: .claude, text: "Ran it.")
        m.steps = [Step(id: UUID().uuidString, kind: .command, tool: "Bash", title: "Ran it", detail: cmd, output: out, failed: failed, done: true)]
        return m
    }
    func made(_ m: [ChatMessage]) -> [String] { ReportCard.pictures(m, since: began, folder: dir).map(\.path) }
    let cart = png("shots/cart one.png", 0.1), pay = png("shots/pay.png", 0.2), done = png("shots/done.png", 0.3), past = png("shots/past.png", 0.4, old: true)
    let icon = png("shots/icon.png", 0.5, side: 32), diff = png("shots/pay-diff.png", 0.6), tmp = png("tmp/look.png", 0.7), copy = png("posts/pay.png", 0.2)
    let show = ChatMessage(author: .claude, text: "![Done](\(done))")
    check("pictures: a command's pictures follow the shown ones, once each", made([show, ran("node shots.js", "saved \(cart)\nsaved \(pay) (12 kB)\nsaved \(done)")]) == [done, cart, pay], "\(made([show, ran("node shots.js", "saved \(cart)\nsaved \(pay)")]))")
    check("pictures: short names are found from the folder, or the one the command moved to", made([ran("cd shots && shoot -o pay.png")]) == [pay] && made([ran("shoot 'shots/cart one.png'")]) == [cart], "\(made([ran("cd shots && shoot -o pay.png")]))")
    check("pictures: old, scratch, tiny, missing and failed ones stay out", made([ran("make", [past, icon, diff, tmp, dir.path + "/gone.png"].joined(separator: "\n")), ran("shoot \(pay)", failed: true)]).isEmpty, "\(made([ran("make", [past, icon, diff, tmp].joined(separator: "\n"))]))")
    check("pictures: the same picture saved twice shows once", made([ran("cp shots/pay.png posts/pay.png", copy)]).count == 1, "")
    let linked = ReportCard.pictures([ChatMessage(author: .claude, text: "See [the cart](\(cart.replacingOccurrences(of: " ", with: "%20"))) and `shots/pay.png`, unlike [before](\(past)).")], since: began, folder: dir)
    check("pictures: one that's only linked or named is shown, with its words", linked.map(\.path) == [cart, pay] && linked.first?.alt == "the cart" && !linked[0].shown, "\(linked)")
    check("pictures: earlier drafts stay out when a later reply shows its own", made([ChatMessage(author: .claude, text: "![Draft](\(cart))"), ran("shoot", "saved \(cart)"), show]) == [done], "")
    var desktop = ChatMessage(author: .claude, text: "![Desktop](\(pay))"), mobile = show
    desktop.step = UUID(); mobile.step = UUID()
    check("pictures: separate steps keep their own finished work", Set(made([desktop, mobile])) == [pay, done], "")
    var clip = ran("ffmpeg", "saved \(pay)")
    clip.text = "[Movie](https://example.invalid/checkout.mp4)"
    var site = clip
    site.text = "Try http://localhost:4217/"
    check("pictures: movies and web previews leave incidental frames out of the report",
          made([clip, site]).isEmpty && made([show, clip]) == [done], "")

    let viewer = PictureViewer()
    let cartURL = URL(fileURLWithPath: cart), payURL = URL(fileURLWithPath: pay), doneURL = URL(fileURLWithPath: done)
    let group = ReportCard.pictures([show, ran("node shots.js", "saved \(cart)\nsaved \(pay)")], since: began, folder: dir)
        .map { URL(fileURLWithPath: $0.path) }
    viewer.open(cartURL, alongside: group + [cartURL, dir.appendingPathComponent("lost.png"), dir.appendingPathComponent("clip.mp4")])
    check("pictures: report opens at the selected image with the rest in display order",
          viewer.current?.url == cartURL && viewer.items.map(\.url) == [doneURL, cartURL, payURL], "")
    func press(_ keyCode: UInt16, modifiers: NSEvent.ModifierFlags = []) -> Bool {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                                          windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                                          isARepeat: false, keyCode: keyCode) else { return false }
        return viewer.navigate(event)
    }
    viewer.zoomed = true
    check("pictures: unmodified arrows change image in either direction and reset zoom",
          press(124, modifiers: [.function, .numericPad]) && viewer.current?.url == payURL && !viewer.zoomed &&
          press(124) && viewer.current?.url == doneURL && press(123) && viewer.current?.url == payURL, "")
    check("pictures: leave shortcuts and unrelated keys alone",
          !press(123, modifiers: .command) && !press(36) && viewer.current?.url == payURL, "")
    viewer.open(payURL, alongside: [payURL, doneURL])
    check("pictures: pending attachments replace the previous group",
          press(123) && viewer.current?.url == doneURL && viewer.items.count == 2, "")
    viewer.close()
    check("pictures: closing the viewer releases arrow keys", !press(124) && viewer.current == nil, "")

    let sent = ChatMessage(author: .you, text: "", files: [cart, pay])
    let response = ChatMessage(author: .claude, text: "![Cart](\(cartURL.absoluteString))\n\n![Done](\(doneURL.absoluteString))")
    let session = Session(record: SessionRecord(id: UUID(), title: "Attachments", updated: Date(),
                                                messages: [sent, response], model: "opus", effort: "medium", folder: dir.path, unread: false))
    let images = PictureViewer.pictures(in: session)
    check("pictures: sent files and file URLs share one chat gallery without duplicates",
          images.map(\.url) == [cartURL, payURL, doneURL] && images.first?.who == "You", "")

    let long = (0..<300).map { _ in ran("build", String(repeating: "wrote out/a.js 12 kB and a/b/c.png\n", count: 170)) }, t0 = Date()
    _ = made(long)
    check("pictures: a long plan is looked through quickly", Date().timeIntervalSince(t0) < 2, "\(Date().timeIntervalSince(t0)) s")
}
