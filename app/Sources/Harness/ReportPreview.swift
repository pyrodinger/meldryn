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
        ("closed", "Interrupted"), ("access", "Access changed"), ("failed", "Failed"),
        ("empty", "Empty reply"), ("other", "Other error")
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
    @StateObject private var form = FeedbackForm()
    @StateObject private var preview = Box(false)
    private var survey: FeedbackSurvey? {
        guard let endpoint = PostHogEndpoint.current else { return nil }
        return FeedbackSurvey(id: endpoint.surveyID, questions: endpoint.questions)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if form.state == .submitted {
                Image(systemName: "checkmark.circle").font(.system(size: 24)).foregroundStyle(Palette.green)
                Text("Feedback submitted").font(Fonts.title)
                Text("Thanks for helping improve Meldryn.").font(Fonts.body).foregroundStyle(Palette.text2)
                HStack {
                    Spacer()
                    PrimaryButton(label: "Done") { dismiss() }.keyboardShortcut(.cancelAction)
                }
            } else if preview.value {
                DiagnosticPreview(attachment: $form.draft.report) { preview.value = false }
            } else {
                editor.disabled(form.state == .sending)
            }
        }
        .padding(24).frame(width: 540, height: form.state == .submitted ? 190 : 444)
        .foregroundStyle(Palette.text).background(Palette.bg)
        .interactiveDismissDisabled(form.state == .sending)
    }

    @ViewBuilder private var editor: some View {
        Text("Send feedback").font(Fonts.title)
        ChoiceTabs(options: FeedbackDraft.Category.allCases.map { ($0.rawValue, $0) }, selected: form.draft.category) {
            form.draft.category = $0
        }
        TextEditor(text: $form.draft.message)
            .accessibilityLabel("Message")
            .font(Fonts.body).scrollContentBackground(.hidden)
            .overlay(alignment: .topLeading) {
                if form.draft.message.isEmpty {
                    Text("What would you like us to know?").font(Fonts.body).foregroundStyle(Palette.text2)
                        .padding(.horizontal, 5).allowsHitTesting(false)
                }
            }
            .padding(10).background(Palette.surface, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.borderStrong))
        TextField("Email for a reply (optional)", text: $form.draft.email)
            .accessibilityLabel("Email for a reply (optional)").textFieldStyle(.plain).font(Fonts.panel)
            .padding(.horizontal, 12).frame(height: 34)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.borderStrong))
        HStack {
            GhostButton(label: form.draft.report == nil ? "Preview diagnostic report" : "Review attached report",
                        icon: form.draft.report == nil ? "doc.text" : "paperclip") { preview.value = true }
            if form.draft.report != nil {
                Button { form.draft.report = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(QuietActionStyle()).accessibilityLabel("Remove report").help("Remove report")
            }
        }
        Text(survey == nil ? "Sending is unavailable. You can copy feedback or save a report." :
                "Sending shares this form with Meldryn via PostHog. Leave out secrets.")
            .font(Fonts.small).foregroundStyle(Palette.text2).fixedSize(horizontal: false, vertical: true)
        if let issue = form.draft.issue {
            Text(issue).font(Fonts.small).foregroundStyle(Palette.red)
        } else if !form.notice.isEmpty {
            Text(form.notice).font(Fonts.small).foregroundStyle(Palette.text2)
        }
        HStack {
            GhostButton(label: "Copy feedback", icon: "doc.on.doc") {
                NSPasteboard.general.clearContents()
                form.notice = NSPasteboard.general.setString(form.draft.copy, forType: .string) ? "Copied." : "Couldn’t copy."
            }.disabled(form.draft.empty)
            Spacer()
            SecondaryButton(label: "Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            if survey != nil {
                PrimaryButton(label: form.state == .sending ? "Sending…" : "Send", action: send)
                    .disabled(form.draft.empty || form.draft.issue != nil)
            }
        }
    }

    private func send() {
        guard let endpoint = PostHogEndpoint.current, let request = form.begin(survey) else { return }
        Task { @MainActor in
            do {
                try await request.submit(to: endpoint)
                form.finish(accepted: true)
            } catch {
                form.finish(accepted: false)
            }
        }
    }
}

private struct DiagnosticPreview: View {
    @Binding var attachment: String?
    let back: () -> Void
    @StateObject private var report = Box<String?>(nil)
    @StateObject private var result = Box("")

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Diagnostic report").font(Fonts.title)
            Text("Only the summary below can be attached. You can also keep a local copy.")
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
                GhostButton(label: "Back", action: back).keyboardShortcut(.cancelAction)
                SecondaryButton(label: "Save report…") { save() }.disabled(report.value == nil)
                if attachment == nil {
                    PrimaryButton(label: "Attach report") { attachment = report.value; back() }.disabled(report.value == nil)
                }
            }
        }
        .task {
            guard report.value == nil else { return }
            if let attachment { report.value = attachment; return }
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
