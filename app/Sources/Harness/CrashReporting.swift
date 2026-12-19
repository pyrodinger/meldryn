import Darwin
import Foundation

/// Read only the fatal crash format for the shipped executable. Apple's report
/// also contains paths, process data, messages and register values. None of
/// those fields are part of the decoded model or passed to the uploader.
struct CrashReport {
    static let bundleID = "com.pyrodinger.harness"
    let incident: UUID   // local deduplication only
    let time: Date
    let properties: [String: Any]

    private struct Header: Decodable {
        let bug_type, bundleID: String
        let slice_uuid, incident_id: UUID
    }
    private struct Body: Decodable {
        struct BundleInfo: Decodable {
            let CFBundleIdentifier, CFBundleShortVersionString, CFBundleVersion: String
        }
        struct Exception: Decodable { let type: String }
        struct Frame: Decodable { let imageIndex, imageOffset: Int? }
        struct Thread: Decodable { let frames: [Frame]? }
        struct Image: Decodable { let uuid: String?; let name, arch: String?; let size: Int? }
        let procName, captureTime: String
        let incident: UUID
        let bundleInfo: BundleInfo
        let exception: Exception
        let isNonFatal, isSimulated: Bool?
        let faultingThread: Int?
        let threads: [Thread]
        let lastExceptionBacktrace: [Frame]?
        let usedImages: [Image]
    }

    private static let fatal: Set<String> = [
        "EXC_BAD_ACCESS", "EXC_BAD_INSTRUCTION", "EXC_ARITHMETIC", "EXC_BREAKPOINT",
        "EXC_CRASH", "EXC_GUARD", "EXC_CORPSE_NOTIFY"
    ]

    init?(_ data: Data, after consent: Date, now: Date) {
        let decoder = JSONDecoder()
        guard let newline = data.firstIndex(of: 10),
              let header = try? decoder.decode(Header.self, from: data[..<newline]),
              header.bug_type == "309", header.bundleID == Self.bundleID,
              let body = try? decoder.decode(Body.self, from: data[(newline + 1)...]),
              body.incident == header.incident_id, body.procName == "Harness",
              body.bundleInfo.CFBundleIdentifier == Self.bundleID,
              body.isNonFatal != true, body.isSimulated != true,
              Self.fatal.contains(body.exception.type) else { return nil }

        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.dateFormat = "yyyy-MM-dd HH:mm:ss.SSSS Z"
        guard let captured = date.date(from: body.captureTime), captured > consent, captured <= now else { return nil }
        let version = body.bundleInfo.CFBundleShortVersionString, build = body.bundleInfo.CFBundleVersion
        guard version.range(of: #"\A[0-9]{1,4}\.[0-9]{1,4}\.[0-9]{1,4}\z"#, options: .regularExpression) != nil,
              build.range(of: #"\A[0-9]{1,9}\z"#, options: .regularExpression) != nil,
              let index = body.usedImages.firstIndex(where: { $0.name == "Harness" && $0.uuid.flatMap(UUID.init(uuidString:)) == header.slice_uuid }),
              let arch = body.usedImages[index].arch, ["arm64", "x86_64"].contains(arch),
              let size = body.usedImages[index].size, (1...Int(UInt32.max)).contains(size) else { return nil }

        var exception: [String: Any] = [
            "type": body.exception.type, "value": "Meldryn terminated unexpectedly",
            "mechanism": ["type": "mach_exception", "handled": false, "synthetic": false]
        ]
        var fields: [String: Any] = [
            "$app_version": version, "$app_build": build, "$exception_level": "fatal",
            "$exception_source": "macos.crash_reporter"
        ]
        // PostHog Apple stack format. Rebase the app to its preferred Mach-O
        // address so no process load addresses or system binaries leave the Mac.
        let base = 0x100000000
        func address(_ offset: Int) -> String { "0x" + String(base + offset, radix: 16) }
        func offsets(_ frames: [Body.Frame]?) -> [Int] {
            (frames ?? []).compactMap { frame in
                guard frame.imageIndex == index, let offset = frame.imageOffset, (0..<size).contains(offset) else { return nil }
                return offset
            }
        }
        var frames = offsets(body.lastExceptionBacktrace)
        if frames.isEmpty, let thread = body.faultingThread, body.threads.indices.contains(thread) {
            frames = offsets(body.threads[thread].frames)
        }
        if !frames.isEmpty {
            let trace: [[String: Any]] = frames.prefix(48).reversed().map { offset in
                ["platform": "apple", "in_app": true, "module": "Harness", "package": "Harness",
                 "image_addr": address(0), "instruction_addr": address(offset)]
            }
            exception["stacktrace"] = ["type": "raw", "frames": trace]
            fields["$debug_images"] = [
                ["type": "macho", "debug_id": header.slice_uuid.uuidString, "code_file": "Harness",
                 "arch": arch, "image_addr": address(0), "image_vmaddr": address(0), "image_size": size]
            ]
        }
        fields["$exception_list"] = [exception]
        incident = header.incident_id
        time = captured
        properties = fields
    }

    static func recent(in directory: URL, after cutoff: Date, now: Date) -> [CrashReport] {
        let folder = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard folder >= 0 else { return [] }
        defer { close(folder) }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        let matching = names.filter {
            $0.range(of: #"\A(?:Meldryn|Harness)-[0-9]{4}-[0-9]{2}-[0-9]{2}-[0-9]{6}[^/]*\.ips\z"#, options: .regularExpression) != nil
        }
        return matching.sorted(by: >).prefix(32).compactMap { name -> CrashReport? in
            let fd = openat(folder, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
            guard fd >= 0 else { return nil }
            defer { close(fd) }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
                  info.st_nlink == 1, (1...4_194_304).contains(info.st_size),
                  info.st_mtimespec.tv_sec >= Int(cutoff.timeIntervalSince1970),
                  let data = try? FileHandle(fileDescriptor: fd, closeOnDealloc: false).read(upToCount: Int(info.st_size)) else { return nil }
            return CrashReport(data, after: cutoff, now: now)
        }
    }
}

@MainActor enum CrashReporting {
    struct Receipt: Codable {
        var event = UUID()
        var request = UUID()
        var distinct = UUID()
        let captured, created: Date
        var attempts = 0
        var finished = false
        var retryAt: Date?
    }

    private static var delivery: Task<Void, Never>?
    private static let consentKey = "CrashReporting.enabledSince"
    private static let receiptsKey = "CrashReporting.receipts"

    static func update(enabled: Bool) {
        guard Bundle.main.bundleIdentifier == CrashReport.bundleID else { return }
        let directory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DiagnosticReports")
        delivery?.cancel()
        delivery = run(enabled: enabled && PostHogEndpoint.current != nil, directory: directory, defaults: .standard) { receipt, properties in
            guard let endpoint = PostHogEndpoint.current else { throw URLError(.notConnectedToInternet) }
            let event = PostHogEndpoint.Event(name: "$exception", id: receipt.event, at: receipt.captured, properties: properties)
            let sent = try await endpoint.post([event], distinctID: receipt.distinct, requestID: receipt.request,
                                               attempt: receipt.attempts, created: receipt.created)
            try sent.confirm(event.id)
        }
    }

    /// Only look for reports from this consent period on a subsequent launch.
    /// A retry keeps its random event ID. Never reuse an analytics identifier.
    static func run(enabled: Bool, directory: URL, defaults: UserDefaults, now: Date = Date(),
                    send: @escaping (Receipt, [String: Any]) async throws -> Void) -> Task<Void, Never>? {
        guard enabled else {
            defaults.removeObject(forKey: consentKey)
            defaults.removeObject(forKey: receiptsKey)
            return nil
        }
        guard let consent = defaults.object(forKey: consentKey) as? Date else {
            defaults.set(now, forKey: consentKey)
            return nil
        }
        let cutoff = max(consent, now.addingTimeInterval(-7 * 86400))
        return Task {
            let reports = await Task.detached(priority: .utility) {
                CrashReport.recent(in: directory, after: cutoff, now: now)
            }.value
            guard !Task.isCancelled else { return }
            var receipts = (try? JSONDecoder().decode([UUID: Receipt].self, from: defaults.data(forKey: receiptsKey) ?? Data())) ?? [:]
            receipts = receipts.filter { $0.value.captured > cutoff }
            @MainActor func save() { defaults.set(try? JSONEncoder().encode(receipts), forKey: receiptsKey) }
            save()
            if receipts.values.contains(where: { ($0.retryAt ?? .distantPast) > now }) { return }
            for report in reports {
                guard !Task.isCancelled, defaults.object(forKey: consentKey) as? Date == consent else { return }
                let id = report.incident
                if receipts[id]?.finished == true { continue }
                var receipt = receipts[id] ?? Receipt(captured: report.time, created: now)
                guard (0..<PostHogEndpoint.maxAttempts).contains(receipt.attempts) else { continue }
                receipt.attempts += 1
                receipt.retryAt = nil
                receipts[id] = receipt
                save()
                var retryAt: Date?
                do { try await send(receipt, report.properties) }
                catch PostHogEndpoint.DeliveryError.rejected {} // The server won't accept this event on a retry.
                catch {
                    let after: Date?
                    if case PostHogEndpoint.DeliveryError.deferred(let date) = error { after = date } else { after = nil }
                    retryAt = PostHogEndpoint.nextAttempt(after: receipt.attempts, retryAfter: after, now: now)
                }
                guard !Task.isCancelled, defaults.object(forKey: consentKey) as? Date == consent else { return }
                receipts[id]?.finished = retryAt == nil || receipt.attempts >= PostHogEndpoint.maxAttempts
                receipts[id]?.retryAt = retryAt
                save()
                if retryAt != nil { return }
            }
        }
    }
}
