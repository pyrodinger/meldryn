import SwiftUI
import UniformTypeIdentifiers

enum ProblemReport {
    private struct Sample: Decodable {
        let outcome: String
        let prep, first, text, tools, total: Double?
    }

    private static let errors = [
        ("signIn", "Sign-in"), ("network", "Network"), ("busy", "Service busy"),
        ("limit", "Plan limit"), ("model", "Model unavailable"), ("long", "Context limit"),
        ("declined", "Declined"), ("missing", "Missing tool"), ("crashed", "Tool crash"),
        ("closed", "Interrupted"), ("other", "Other error")
    ]

    static func render(_ data: Data, version: String, system: OperatingSystemVersion) -> String {
        let release = version.range(of: #"\A[0-9]{1,4}(\.[0-9]{1,4}){1,3}\z"#, options: .regularExpression) == nil ? "source" : version
        var lines = ["Meldryn \(release)", "macOS \(system.majorVersion).\(system.minorVersion).\(system.patchVersion)", ""]
        let decoder = JSONDecoder()
        let allowed = Set(errors.map { $0.0 } + ["done", "stopped"])
        let samples = data.split(separator: 10).suffix(100).compactMap { row -> Sample? in
            guard let sample = try? decoder.decode(Sample.self, from: Data(row)), allowed.contains(sample.outcome) else { return nil }
            return sample
        }
        guard !samples.isEmpty else { return (lines + ["No recent reply measurements available."]).joined(separator: "\n") }
        let counts = Dictionary(grouping: samples, by: \.outcome).mapValues(\.count)
        lines.append("Recent replies   \(samples.count)")
        lines.append("Completed   \(counts["done", default: 0])")
        lines.append("Stopped   \(counts["stopped", default: 0])")
        let issues = errors.compactMap { key, name in counts[key].map { "\(name)   \($0)" } }
        lines += ["", "Errors"] + (issues.isEmpty ? ["None recorded"] : issues)
        let timings: [(String, KeyPath<Sample, Double?>)] = [
            ("Preparation", \.prep), ("First activity", \.first), ("First word", \.text),
            ("Tool time", \.tools), ("Total", \.total)
        ]
        var measurements: [String] = []
        for (label, field) in timings {
            let values = samples.compactMap { $0[keyPath: field] }.filter { $0.isFinite && $0 >= 0 }.sorted()
            guard !values.isEmpty else { continue }
            let middle = values.count / 2
            let median = values.count.isMultiple(of: 2) ? values[middle - 1] / 2 + values[middle] / 2 : values[middle]
            measurements.append("\(label)   " + String(format: "%.3f s", locale: Locale(identifier: "en_US_POSIX"), median) + " (\(values.count))")
        }
        if !measurements.isEmpty { lines += ["", "Median times (samples)"] + measurements }
        return lines.joined(separator: "\n")
    }

    static func preview() -> String {
        Readings.flush()
        var data = Data()
        if let file = try? FileHandle(forReadingFrom: Readings.file) {
            defer { try? file.close() }
            if let size = try? file.seekToEnd() {
                let limit: UInt64 = 256 * 1024
                do {
                    try file.seek(toOffset: size > limit ? size - limit : 0)
                    data = try file.read(upToCount: Int(limit)) ?? Data()
                    if size > limit { data = Data(data.drop(while: { $0 != 10 })) }
                } catch { data = Data() }
            }
        }
        return render(data, version: BuildInfo.version, system: ProcessInfo.processInfo.operatingSystemVersion)
    }
}

struct ReportPreview: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var report = Box<String?>(nil)
    @StateObject private var result = Box("")

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Report a problem").font(Fonts.title)
            Text("Review this file before sharing it. Nothing is sent.")
                .font(Fonts.small).foregroundStyle(Palette.text2)
            VStack(spacing: 10) {
                HStack {
                    Text("meldryn-report.txt").font(Fonts.smallStrong)
                    Spacer()
                    Button("Copy") {
                        guard let text = report.value else { return }
                        NSPasteboard.general.clearContents()
                        result.value = NSPasteboard.general.setString(text, forType: .string) ? "Copied." : "Couldn’t copy."
                    }.buttonStyle(QuietActionStyle()).disabled(report.value == nil)
                }
                Rectangle().fill(Palette.border).frame(height: 1)
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(Array((report.value ?? "Preparing preview…").components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in
                            let fields = line.components(separatedBy: "   ")
                            HStack {
                                Text(fields[0]).foregroundStyle(fields.count == 1 ? Palette.text : Palette.text2)
                                Spacer()
                                if fields.count > 1 { Text(fields[1]).monospacedDigit() }
                            }
                        }
                    }.textSelection(.enabled).font(Fonts.small)
                }
            }
            .padding(14).background(Palette.surface, in: RoundedRectangle(cornerRadius: 10))
            Text("Excludes messages, attachments, file paths, account details and keys.")
                .font(Fonts.small).foregroundStyle(Palette.text2)
            HStack {
                if !result.value.isEmpty { Text(result.value).font(Fonts.small).foregroundStyle(Palette.text2) }
                Spacer()
                SecondaryButton(label: "Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                PrimaryButton(label: "Save report…") { save() }.disabled(report.value == nil)
            }
        }
        .padding(24).frame(width: 540, height: 438).foregroundStyle(Palette.text).background(Palette.bg)
        .task {
            guard report.value == nil else { return }
            let text = await Task.detached(priority: .utility) { ProblemReport.preview() }.value
            if !Task.isCancelled { report.value = text }
        }
    }

    private func save() {
        guard let text = report.value else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "meldryn-report.txt"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            result.value = "Report saved."
        } catch { result.value = "Couldn’t save. Choose a different location." }
    }
}
