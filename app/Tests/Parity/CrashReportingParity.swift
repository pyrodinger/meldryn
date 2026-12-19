import Foundation

@MainActor func crashReportingParity(work: URL) {
    let root = work.appendingPathComponent("synthetic-crashes")
    let suite = "Meldryn.CrashFixture.\(UUID().uuidString)"
    guard let defaults = UserDefaults(suiteName: suite) else { return check("Crash · fixture home", false, "") }
    defer { defaults.removePersistentDomain(forName: suite) }

    Sharing.initializeCrashPreference(in: defaults)
    check("Crash · fresh install shares crashes only",
          defaults.bool(forKey: Sharing.crashes) && !defaults.bool(forKey: Sharing.usage) && !defaults.bool(forKey: Sharing.asked), "")
    defaults.set(true, forKey: Sharing.asked)
    Sharing.initializeCrashPreference(in: defaults)
    check("Crash · dismissing the new notice keeps crash sharing on", defaults.bool(forKey: Sharing.crashes), "")
    defaults.removeObject(forKey: Sharing.crashes)
    Sharing.initializeCrashPreference(in: defaults)
    check("Crash · a previous Keep sharing off choice survives an upgrade", !defaults.bool(forKey: Sharing.crashes), "")
    defaults.set(false, forKey: Sharing.asked)
    defaults.set(false, forKey: Sharing.crashes)
    defaults.set(true, forKey: Sharing.usage)
    Sharing.initializeCrashPreference(in: defaults)
    check("Crash · a saved opt-out and independent usage opt-in survive relaunch",
          !defaults.bool(forKey: Sharing.crashes) && defaults.bool(forKey: Sharing.usage), "")

    let image = UUID(), id = UUID()
    let now = ISO8601DateFormatter().date(from: "2025-02-14T12:00:00Z")!
    func fixture(name: String = "Harness", bundle: String = "com.pyrodinger.harness", build: String = "11",
                 incident: UUID = id, type: String = "EXC_BREAKPOINT", arch: String = "arm64") -> Data {
        Data("""
        {"bug_type":"309","bundleID":"\(bundle)","incident_id":"\(incident)","slice_uuid":"\(image)"}
        {"incident":"\(incident)","procName":"\(name)","captureTime":"2025-02-14 11:59:59.0123 +0000",
        "bundleInfo":{"CFBundleShortVersionString":"0.3.7","CFBundleVersion":"\(build)","CFBundleIdentifier":"\(bundle)"},
        "procPath":"/Users/PRIVATE","exception":{"type":"\(type)","message":"PRIVATE"},
        "usedImages":[{"name":"PRIVATE"},{"uuid":"\(image)","arch":"\(arch)","name":"Harness","size":9000,"path":"/PRIVATE"}],
        "faultingThread":1,"threads":[{"frames":[{"imageIndex":1,"imageOffset":130}]},{"name":"PRIVATE","frames":[
        {"imageIndex":0,"imageOffset":12},{"imageIndex":1,"imageOffset":16,"symbol":"PRIVATE"},
        {"imageIndex":1,"imageOffset":-1},{"imageIndex":1,"imageOffset":9000},{"imageIndex":1,"imageOffset":32}]}]}
        """.utf8)
    }
    let consent = now.addingTimeInterval(-2)
    func parse(_ data: Data) -> CrashReport? { CrashReport(data, after: consent, now: now) }
    let props = parse(fixture())?.properties ?? [:]
    let json = (try? JSONSerialization.data(withJSONObject: props)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    let error = (props["$exception_list"] as? [[String: Any]])?.first
    let frames = (error?["stacktrace"] as? [String: Any])?["frames"] as? [[String: Any]]
    check("Crash · only app frames, outermost first, with the matching binary UUID",
          props["$exception_level"] as? String == "fatal" && json.contains(image.uuidString) &&
          frames?.compactMap { $0["instruction_addr"] as? String } == ["0x100000020", "0x100000010"], "")
    check("Crash · no raw messages, addresses, paths, process identifiers or incident IDs",
          !json.isEmpty && !json.contains("PRIVATE") && !json.contains(id.uuidString), "")
    check("Crash · both CPU architectures, only eligible fatal reports",
          parse(fixture(arch: "x86_64")) != nil &&
          [fixture(name: "HarnessTools"), fixture(bundle: "another.app"), fixture(type: "PRIVATE"), fixture(build: "PRIVATE"),
           fixture(arch: "PRIVATE"), Data("malformed".utf8)].allSatisfy { parse($0) == nil }, "")
    check("Crash · no pre-consent or future backfill",
          CrashReport(fixture(), after: now, now: now) == nil &&
          CrashReport(fixture(), after: consent, now: consent) == nil, "")

    let file = root.appendingPathComponent("Harness-2025-02-14-115959.ips")
    do {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try fixture().write(to: file)
        try fixture().write(to: root.appendingPathComponent("Meldryn-2025-02-14-115959.ips"))
        let unrelated = root.appendingPathComponent("Another-2025-02-14-115959.ips")
        try fixture(incident: UUID()).write(to: unrelated)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("Harness-2025-02-14-115958.ips"), withDestinationURL: unrelated)
    } catch { return check("Crash · temporary fixtures", false, "") }
    check("Crash · only expected filenames and regular files", CrashReport.recent(in: root, after: consent, now: now).count == 2, "")

    var sent: [CrashReporting.Receipt] = []
    func launch(_ enabled: Bool, at when: Date = now) {
        guard let task = CrashReporting.run(enabled: enabled, directory: root, defaults: defaults, now: when, send: { event, _ in
            sent.append(event)
            if sent.count == 1 { throw URLError(.notConnectedToInternet) }
        }) else { return }
        var done = false
        Task { @MainActor in await task.value; done = true }
        let limit = Date().addingTimeInterval(3)
        while !done && Date() < limit { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        if !done { task.cancel(); check("Crash · delivery finished", false, "") }
    }
    launch(false)
    launch(true, at: consent)
    check("Crash · no collection while off or on initial opt-in", sent.isEmpty, "")
    launch(true)
    launch(true)
    check("Crash · immediate relaunch observes the retry delay", sent.count == 1, "")
    launch(true, at: now.addingTimeInterval(60))
    launch(true, at: now.addingTimeInterval(120))
    check("Crash · failed send retries with the same opaque IDs and capture time only once",
          sent.map(\.attempts) == [1, 2] && sent[0].event == sent[1].event && sent[0].event != id &&
          sent[0].request == sent[1].request && sent[0].distinct == sent[1].distinct &&
          sent[0].captured < sent[0].created && sent[0].captured == sent[1].captured, "")
    launch(false)
    launch(true, at: now.addingTimeInterval(180))
    launch(true, at: now.addingTimeInterval(240))
    check("Crash · re-enabling cannot import a report from a prior consent period", sent.count == 2, "")
}
