import AppKit
import SwiftUI
import UserNotifications

/// Something Harness does later: a reminder (a notification) or a task (a prompt run in a new chat).
/// Harness runs them while it's open; ones that came due while it was closed run when it opens.
struct ScheduledTask: Codable, Identifiable, Equatable {
    enum Repeat: String, Codable, CaseIterable {
        case once, every15, every30, hourly, daily, weekdays, weekly
        var name: String {
            switch self { case .once: "Once"; case .every15: "Every 15 min"; case .every30: "Every 30 min"; case .hourly: "Every hour"
            case .daily: "Every day"; case .weekdays: "Weekdays"; case .weekly: "Every week" }
        }
        /// "every 15 minutes", "15m", "30 min", "hourly" → a repeat.
        static func read(_ s: String) -> Repeat {
            let t = s.lowercased()
            if let r = Repeat(rawValue: t) { return r }
            if t.contains("15") { return .every15 }
            if t.contains("30") { return .every30 }
            if t.contains("hour") { return .hourly }
            if t.contains("weekday") { return .weekdays }
            if t.contains("week") { return .weekly }
            if t.contains("day") { return .daily }
            return .once
        }
    }
    var id = UUID()
    var title: String
    var prompt: String?             // nil = a plain reminder
    var next: Date
    var repeats: Repeat = .once
    var model: String
    var folder: String?
    var on = true
    var source: String?             // the chat block it came from, so its card knows it was added
    var lastRun: Date?
    var chat: UUID? = nil           // a check-in: runs in this chat instead of a new one
    var lastNew: Bool? = nil        // a check-in's last look found something

    var isReminder: Bool { (prompt ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// "Weekdays at 08:00", "Today at 15:30 · once"
    var when: String {
        let time = next.formatted(date: .omitted, time: .shortened)
        switch repeats {
        case .once:
            let day = Calendar.current.isDateInToday(next) ? "Today" : Calendar.current.isDateInTomorrow(next) ? "Tomorrow"
                : next.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
            return "\(day) at \(time) · once"
        case .every15: return "Every 15 min"
        case .every30: return "Every 30 min"
        case .hourly: return "Every hour from \(time)"
        case .daily: return "Every day at \(time)"
        case .weekdays: return "Weekdays at \(time)"
        case .weekly: return "\(next.formatted(.dateTime.weekday(.wide)))s at \(time)"
        }
    }

    /// The run after this one, or nil when it was the only one.
    func following(after now: Date = Date()) -> Date? {
        let cal = Calendar.current
        var d = next
        repeat {
            switch repeats {
            case .once: return nil
            case .every15: d = cal.date(byAdding: .minute, value: 15, to: d)!
            case .every30: d = cal.date(byAdding: .minute, value: 30, to: d)!
            case .hourly: d = cal.date(byAdding: .hour, value: 1, to: d)!
            case .daily: d = cal.date(byAdding: .day, value: 1, to: d)!
            case .weekly: d = cal.date(byAdding: .day, value: 7, to: d)!
            case .weekdays:
                repeat { d = cal.date(byAdding: .day, value: 1, to: d)! } while cal.isDateInWeekend(d)
            }
        } while d <= now
        return d
    }
}

/// The JSON a reply puts in a ```schedule block.
struct ScheduleSpec: Equatable {
    var title: String
    var prompt: String?
    var at: Date
    var repeats: ScheduledTask.Repeat
    var raw: String
    var here = false                // a check-in in this chat

    static func read(_ json: String) -> ScheduleSpec? {
        guard let o = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] else { return nil }
        let title = (o["title"] ?? o["name"] ?? o["text"]) as? String ?? "Reminder"
        let at = (o["at"] ?? o["time"] ?? o["when"]) as? String ?? ""
        let date = parse(at) ?? Date().addingTimeInterval(3600)
        let rep = ScheduledTask.Repeat.read((o["repeat"] ?? o["repeats"]) as? String ?? "once")
        let prompt = (o["prompt"] as? String).flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        let here = (o["here"] as? Bool) ?? ((o["in"] as? String)?.lowercased().contains("chat") ?? false)
        // A check-in starts now: its first look is the next one.
        let first = here && (o["at"] ?? o["time"] ?? o["when"]) == nil ? Date() : date
        return ScheduleSpec(title: title, prompt: prompt, at: first, repeats: rep, raw: json.trimmingCharacters(in: .whitespacesAndNewlines), here: here)
    }

    private static func parse(_ s: String) -> Date? {
        for f in ["yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd HH:mm", "HH:mm"] {
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.dateFormat = f
            if let d = df.date(from: s) {
                guard f == "HH:mm" else { return d }
                // A time alone means the next time it comes round.
                let cal = Calendar.current
                let c = cal.dateComponents([.hour, .minute], from: d)
                let today = cal.date(bySettingHour: c.hour ?? 9, minute: c.minute ?? 0, second: 0, of: Date())!
                return today > Date() ? today : cal.date(byAdding: .day, value: 1, to: today)!
            }
        }
        return ISO8601DateFormatter().date(from: s)
    }
}

// MARK: Running them

extension AppModel {
    var schedulesFile: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Harness/schedules.json")
    }

    func loadSchedules() {
        if let list = Store.shared.read([ScheduledTask].self, from: schedulesFile) {
            schedules = list
        }
        let timer = Timer(timeInterval: 20, repeats: true) { [weak self] _ in self?.runDueSchedules() }
        RunLoop.main.add(timer, forMode: .common)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.runDueSchedules() }
        updateWake()
    }

    func saveSchedules() {
        Store.shared.save(schedules, to: schedulesFile)
        updateWake()
    }

    func addSchedule(_ t: ScheduledTask) {
        schedules.append(t)
        saveSchedules()
        guard Bundle.main.bundleIdentifier != nil else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func updateSchedule(_ t: ScheduledTask) {
        guard let i = schedules.firstIndex(where: { $0.id == t.id }) else { return }
        schedules[i] = t
        saveSchedules()
    }

    func removeSchedule(_ t: ScheduledTask) {
        schedules.removeAll { $0.id == t.id }
        saveSchedules()
    }

    /// Runs whatever has come due: a reminder notifies; a task starts a new chat with its prompt.
    func runDueSchedules() {
        let now = Date()
        var ran = false
        for i in schedules.indices where schedules[i].on && schedules[i].next <= now {
            let t = schedules[i]
            if let chat = t.chat {
                // A check-in waits for its chat to be free; a deleted chat ends it.
                guard let s = sessions.first(where: { $0.id == chat }) else { schedules[i].on = false; ran = true; continue }
                if s.isWorking || !s.sideRuns.isEmpty { continue }
                checkIn(t, in: s)
                schedules[i].lastRun = now
                if let next = t.following(after: now) { schedules[i].next = next } else { schedules[i].on = false }
                ran = true
                continue
            }
            if t.isReminder {
                notify(title: t.title, body: "Reminder")
            } else {
                let s = Session(record: SessionRecord(id: UUID(), title: t.title, updated: now, messages: [], claudeSessionId: nil,
                                                      model: t.model, effort: defaultEffort, folder: t.folder ?? scratch.path, unread: true))
                s.titled = true
                s.access = .acceptEdits
                s.scheduled = true
                sessions.insert(s, at: 0)
                send(t.prompt ?? t.title, in: s)
            }
            schedules[i].lastRun = now
            if let next = t.following(after: now) { schedules[i].next = next } else { schedules[i].on = false }
            ran = true
        }
        if ran { saveSchedules() }
    }

    func notify(title: String, body: String, session: UUID? = nil) {
        lastNotification = (title, body)
        guard Bundle.main.bundleIdentifier != nil else { return }   // notifications need the app bundle
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        c.sound = .default
        if let session { c.userInfo = ["session": session.uuidString] }   // clicking it opens that chat
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }

    /// A chat needs you (an approval, an answer, a plan) while you're elsewhere: one notification per wait.
    func waiting(_ s: Session, _ title: String, _ what: String) {
        // One at a time: the rest are there when you answer. Also with the chat in front, where it's easy
        // to miss while you read further up.
        let side = s.sideRuns.reduce(0) { $0 + $1.approvals.count + $1.questions.count }
        guard s.approvals.count + s.questions.count + s.plans.count + side == 1 else { return }
        notify(title: title, body: [what, s.title].filter { !$0.isEmpty }.joined(separator: " · "), session: s.id)
    }

    // MARK: Running when closed

    static let wakeLabel = "com.pyrodinger.harness.wake"
    var wakeFile: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents/\(Self.wakeLabel).plist")
    }

    /// Keeps one launchd agent that opens Harness, hidden, at the next task's time. Harness runs what's
    /// due, sets the agent for the one after, and closes again. Off: no agent.
    func updateWake() {
        let live = Bundle.main.bundleIdentifier != nil   // the app itself; test kits only write the file
        let next = schedules.filter(\.on).map(\.next).min()
        guard runWhenClosed, let next else {
            if FileManager.default.fileExists(atPath: wakeFile.path) {
                if live { _ = Git.spawn(["/bin/launchctl", "bootout", "gui/\(getuid())/\(Self.wakeLabel)"], env: [:]) }
                try? FileManager.default.removeItem(at: wakeFile)
            }
            return
        }
        let c = Calendar.current.dateComponents([.month, .day, .hour, .minute], from: max(next, Date().addingTimeInterval(60)))
        let plist: [String: Any] = [
            "Label": Self.wakeLabel,
            "ProgramArguments": ["/usr/bin/open", "-g", "-j", "-a", Bundle.main.bundlePath, "--args", "--wake"],
            "StartCalendarInterval": ["Month": c.month ?? 1, "Day": c.day ?? 1, "Hour": c.hour ?? 0, "Minute": c.minute ?? 0],
        ]
        guard let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0),
              data != (try? Data(contentsOf: wakeFile)) else { return }   // unchanged: leave launchd alone
        try? FileManager.default.createDirectory(at: wakeFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        if live { _ = Git.spawn(["/bin/launchctl", "bootout", "gui/\(getuid())/\(Self.wakeLabel)"], env: [:]) }
        guard (try? data.write(to: wakeFile, options: .atomic)) != nil else { return }
        if live { _ = Git.spawn(["/bin/launchctl", "bootstrap", "gui/\(getuid())", wakeFile.path], env: [:]) }
    }

    /// Opened by the agent: once what was due has finished, close again, unless you started using Harness.
    func quitAfterWake() {
        var used = false
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in used = true }
        let timer = Timer(timeInterval: 15, repeats: true) { [weak self] t in
            guard let self, !used else { t.invalidate(); return }
            if !self.sessions.contains(where: { $0.isWorking }) { NSApp.terminate(nil) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { RunLoop.main.add(timer, forMode: .common) }
    }
}

// MARK: The card in a chat

/// A reply's ```schedule block: what and when, and one click to add it.
struct ScheduleCard: View {
    @Environment(AppModel.self) private var model
    let spec: ScheduleSpec

    var body: some View {
        let added = model.schedules.contains { $0.source == spec.raw }
        if spec.here, spec.prompt != nil { CheckInOffer(spec: spec) } else {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: spec.prompt == nil ? "bell" : "clock").font(.system(size: 14)).foregroundStyle(Palette.accent)
                Text(spec.prompt == nil ? "Reminder" : "Scheduled task").font(Fonts.smallStrong).foregroundStyle(Palette.text)
                Spacer()
                Text(preview.when).font(Fonts.small).foregroundStyle(Palette.text2)
            }
            Text(spec.title).font(Fonts.bodyStrong).foregroundStyle(Palette.text)
            if let p = spec.prompt {
                Text(p).font(Fonts.small).foregroundStyle(Palette.text2).lineLimit(4).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                if added {
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.green)
                    Text("Added").font(Fonts.smallStrong).foregroundStyle(Palette.text)
                    GhostButton(label: "See scheduled") { model.showSchedules = true }
                } else {
                    PrimaryButton(label: spec.prompt == nil ? "Add reminder" : "Add task") { model.addSchedule(preview) }
                    SecondaryButton(label: "Change") { model.editing = preview; model.showSchedules = true }
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(added ? Palette.border : Palette.accent))
        }
    }

    private var preview: ScheduledTask {
        ScheduledTask(title: spec.title, prompt: spec.prompt, next: spec.at, repeats: spec.repeats,
                      model: model.selected?.model ?? model.defaultModel, folder: model.selected.map { $0.folder.path },
                      source: spec.raw)
    }
}

// MARK: The Scheduled page

/// Everything scheduled: on/off, edit, delete, and New task.
struct SchedulesView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "clock").font(.system(size: 16)).foregroundStyle(Palette.text2)
                Text("Scheduled").font(Fonts.title).foregroundStyle(Palette.text)
                Spacer()
                PrimaryButton(label: "New task", icon: "plus") {
                    model.editing = ScheduledTask(title: "", prompt: "", next: Date().addingTimeInterval(3600), model: model.defaultModel)
                }
            }
            .padding(.horizontal, 24).frame(height: 64)
            .overlay(alignment: .bottom) { Rectangle().fill(Palette.border).frame(height: 1) }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    RunWhenClosedRow()
                    if let e = model.editing {
                        ScheduleEditor(task: e).id(e.id)
                    }
                    if model.schedules.isEmpty && model.editing == nil {
                        VStack(spacing: 8) {
                            Text("Nothing scheduled").font(Fonts.bodyStrong).foregroundStyle(Palette.text)
                            Text("Ask any model “remind me…” or “every weekday, do…”, or add a task here.")
                                .font(Fonts.small).foregroundStyle(Palette.text2).multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: 420).frame(maxWidth: .infinity).padding(.top, 80)
                    }
                    ForEach(model.schedules.sorted { $0.next < $1.next }) { t in ScheduleRow(task: t) }
                }
                .frame(maxWidth: 720).padding(24).frame(maxWidth: .infinity)
            }
            .scrollIndicators(.hidden)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Whether tasks still run when Harness is closed.
private struct RunWhenClosedRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "moon").font(.system(size: 13)).foregroundStyle(Palette.text2).frame(width: 16)
            VStack(alignment: .leading, spacing: 0) {
                Text("Run tasks when Meldryn is closed").font(Fonts.smallStrong).foregroundStyle(Palette.text)
                Text(model.runWhenClosed ? "Meldryn opens in the background at a task’s time, runs it, and closes again."
                     : "Off: tasks wait until you open Meldryn, then run.")
                    .font(Fonts.small).foregroundStyle(Palette.text2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Switch(on: Binding(get: { model.runWhenClosed }, set: { model.runWhenClosed = $0 }))
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.border))
    }
}

private struct ScheduleRow: View {
    @Environment(AppModel.self) private var model
    let task: ScheduledTask

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: task.isReminder ? "bell" : "clock").font(.system(size: 13)).foregroundStyle(Palette.text2).frame(width: 16)
            VStack(alignment: .leading, spacing: 0) {
                Text(task.title).font(Fonts.smallStrong).foregroundStyle(Palette.text)
                Text(task.when + " · " + (task.isReminder ? "Reminder" : ModelChoice.displayName(nil, fallback: task.model)))
                    .font(Fonts.small).foregroundStyle(Palette.text2)
            }
            Spacer()
            QuietButton(icon: nil, label: "Edit", color: Palette.text2) { model.editing = task }
            QuietButton(icon: "trash", label: "Delete", color: Palette.text2) { model.removeSchedule(task) }
            Switch(on: Binding(get: { task.on }, set: { var t = task; t.on = $0
                if $0, t.next < Date() { t.next = t.following() ?? Date().addingTimeInterval(3600) }
                model.updateSchedule(t) }))
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.border))
    }
}

/// Make or change a task: title, what to do (empty = just remind me), when, how often, which model.
private struct ScheduleEditor: View {
    @Environment(AppModel.self) private var model
    @StateObject private var t: Box<ScheduledTask>
    private let isNew: Bool

    init(task: ScheduledTask) {
        _t = StateObject(wrappedValue: Box(task))
        isNew = !AppModel.shared.schedules.contains { $0.id == task.id }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(isNew ? "New task" : "Edit task").font(Fonts.smallStrong).foregroundStyle(Palette.text)
            field("Title") {
                TextField("Morning brief", text: $t.value.title).textFieldStyle(.plain).font(Fonts.small).foregroundStyle(Palette.text)
            }
            field("What to do (leave empty for a plain reminder)") {
                TextField("Summarise my unread email and list what needs a reply", text: Binding(get: { t.value.prompt ?? "" }, set: { t.value.prompt = $0 }), axis: .vertical)
                    .textFieldStyle(.plain).font(Fonts.small).foregroundStyle(Palette.text).lineLimit(2...6)
            }
            HStack(spacing: 12) {
                field("First time") {
                    DatePicker("", selection: $t.value.next).labelsHidden().datePickerStyle(.field)
                }
                field("Repeat") {
                    Picker("", selection: $t.value.repeats) {
                        ForEach(ScheduledTask.Repeat.allCases, id: \.self) { Text($0.name).tag($0) }
                    }
                    .labelsHidden()
                }
                field("Model") {
                    Picker("", selection: $t.value.model) {
                        ForEach(ModelChoice.claude + ModelChoice.gpt) { Text($0.name).tag($0.id) }
                    }
                    .labelsHidden()
                }
            }
            HStack(spacing: 8) {
                PrimaryButton(label: isNew ? "Add" : "Save") {
                    var v = t.value
                    v.title = v.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !v.title.isEmpty else { return }
                    v.on = true
                    if isNew { model.addSchedule(v) } else { model.updateSchedule(v) }
                    model.editing = nil
                }
                SecondaryButton(label: "Cancel") { model.editing = nil }
            }
        }
        .padding(16)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.accent))
    }

    private func field<C: View>(_ label: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(Fonts.small).foregroundStyle(Palette.text2)
            c().padding(.horizontal, 8).frame(minHeight: 32)
                .background(Palette.bg, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.borderStrong))
        }
    }
}
