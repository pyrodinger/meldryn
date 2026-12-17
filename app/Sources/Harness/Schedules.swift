import AppKit
import SwiftUI
import UserNotifications

/// Something Harness does later: a reminder (a notification) or a task (a prompt run in a new chat).
/// Harness runs them while it's open; ones that came due while it was closed run when it opens.
struct ScheduleRun: Codable, Identifiable, Equatable {
    enum Outcome: String, Codable {
        case running = "Running", finished = "Finished", quiet = "Nothing new", failed = "Failed"
        case stopped = "Stopped", reminded = "Reminder", missed = "Chat unavailable", interrupted = "Interrupted"
    }
    var id = UUID()
    let date: Date
    let session: UUID?
    var message: UUID?
    var result: Outcome
}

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

    var reminderChat: UUID?
    var reminderMessage: UUID?
    var snoozedUntil: Date?
    var history: [ScheduleRun]?

    var effectiveNext: Date { snoozedUntil ?? next }
    var isReminder: Bool { (prompt ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    static func reminder(title: String, session: UUID, message: UUID, at date: Date) -> Self {
        Self(title: title, next: date, model: "", reminderChat: session, reminderMessage: message)
    }

    mutating func record(_ run: ScheduleRun) {
        history = [run] + Array((history ?? []).prefix(29))
        lastRun = run.date
        snoozedUntil = nil
        if let following = following(after: run.date) { next = following } else { on = false }
    }

    mutating func resume(at now: Date = Date()) {
        if effectiveNext <= now {
            next = following(after: now) ?? now.addingTimeInterval(3600)
            snoozedUntil = nil
        }
        on = true
    }

    mutating func apply(_ edits: Self, original: Self) {
        title = edits.title
        if reminderChat == nil { prompt = edits.prompt; model = edits.model }
        repeats = edits.repeats
        if edits.next != original.next { next = edits.next; snoozedUntil = nil }
    }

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
            for i in schedules.indices where schedules[i].history?.first?.result == .running {
                schedules[i].history?[0].result = .interrupted
            }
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
        if let source = t.source, Workspace.shared.removedTask?.source == source { Workspace.shared.removedTask = nil }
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
        guard let current = schedules.first(where: { $0.id == t.id }) else { return }
        Workspace.shared.removedTask = current
        if editing?.id == t.id { editing = nil }
        schedules.removeAll { $0.id == t.id }
        saveSchedules()
    }

    func undoRemoveSchedule() {
        guard var t = Workspace.shared.removedTask, !schedules.contains(where: {
            $0.id == t.id || (t.source != nil && $0.source == t.source)
        }) else { return }
        if t.on && t.effectiveNext <= Date() { t.on = false }
        Workspace.shared.removedTask = nil
        addSchedule(t)
    }

    func runDueSchedules() {
        let now = Date()
        for i in schedules.indices where schedules[i].on && schedules[i].effectiveNext <= now {
            let t = schedules[i]
            if t.history?.first?.result == .running { continue }
            if t.isReminder || t.reminderChat != nil {
                let id = t.reminderChat
                let valid = id == nil || sessions.contains { s in
                    s.id == id && s.messages.contains(where: { $0.id == t.reminderMessage })
                }
                schedules[i].record(ScheduleRun(date: now, session: id, message: t.reminderMessage, result: valid ? .reminded : .missed))
                if !valid { schedules[i].on = false }
                saveSchedules()
                if valid {
                    notify(title: t.title, body: id == nil ? "Reminder" : "Open message", session: id, message: t.reminderMessage, kind: .schedule)
                }
            } else if let chat = t.chat {
                guard let s = sessions.first(where: { $0.id == chat }) else {
                    schedules[i].on = false; saveSchedules(); continue
                }
                guard canCheckIn(s) else { continue }
                schedules[i].record(ScheduleRun(date: now, session: chat, result: .running))
                saveSchedules()
                checkIn(t, in: s)
            } else {
                let s = Session(record: SessionRecord(id: UUID(), title: t.title, updated: now, messages: [], claudeSessionId: nil,
                                                      model: t.model, effort: defaultEffort, folder: t.folder ?? scratch.path, unread: true))
                s.titled = true
                s.access = .acceptEdits
                s.scheduled = true
                schedules[i].record(ScheduleRun(date: now, session: s.id, result: .running))
                saveSchedules()
                sessions.insert(s, at: 0)
                send(t.prompt ?? t.title, in: s)
            }
        }
    }

    func canCheckIn(_ s: Session) -> Bool {
        !s.isWorking && s.sideRuns.isEmpty && s.turns.isEmpty && s.queued.isEmpty &&
        !s.needsYou && s.plan?.live != true && s.plan?.phase != .proposed &&
        s.linkedAsk == nil && s.replying == nil && !s.deleted
    }

    func recordScheduledReply(_ s: Session, error: String?, stopped: Bool) {
        guard let i = schedules.firstIndex(where: {
            $0.history?.first?.session == s.id && $0.history?.first?.result == .running
        }) else { return }
        schedules[i].history?[0].message = s.messages.last?.id
        schedules[i].history?[0].result = stopped ? .stopped : error == nil ? .finished : .failed
        saveSchedules()
        if s.scheduled && !stopped {
            notify(title: s.title, body: error == nil ? "Task complete" : "Task failed", session: s.id,
                   message: s.messages.last?.id, kind: .schedule)
        }
    }

    func notify(title: String, body: String, session: UUID? = nil, message: UUID? = nil, kind: AlertKind = .completion) {
        if let session, Workspace.shared.index.alerts[session]?.permits(kind) == false { return }
        let defaults = UserDefaults.standard
        if kind == .completion && !defaults.bool(forKey: "notifyCompletions") { return }
        if kind == .failure, defaults.object(forKey: "notifyFailures") as? Bool == false { return }
        if kind == .request, defaults.object(forKey: "notifyRequests") as? Bool == false { return }
        if kind == .schedule, defaults.object(forKey: "notifySchedules") as? Bool == false { return }
        lastNotification = (title, body)
        guard Bundle.main.bundleIdentifier != nil else { return }   // notifications need the app bundle
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        c.sound = .default
        if let session { c.userInfo = ["session": session.uuidString] }   // clicking it opens that chat
        if let message { c.userInfo["message"] = message.uuidString }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }

    /// A chat needs you (an approval, an answer, a plan) while you're elsewhere: one notification per wait.
    func waiting(_ s: Session, _ title: String, _ what: String) {
        // One at a time: the rest are there when you answer. Also with the chat in front, where it's easy
        // to miss while you read further up.
        let side = s.sideRuns.reduce(0) { $0 + $1.approvals.count + $1.questions.count }
        guard s.approvals.count + s.questions.count + s.plans.count + side == 1 else { return }
        notify(title: title, body: [what, s.title].filter { !$0.isEmpty }.joined(separator: " · "), session: s.id, kind: .request)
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
        let next = schedules.filter(\.on).map(\.effectiveNext).min()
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

    @StateObject private var selection = Box<UUID?>(nil)
    @StateObject private var hover = Box<UUID?>(nil)

    var body: some View {
        let tasks = model.schedules.sorted { $0.effectiveNext < $1.effectiveNext }
        GeometryReader { geo in
            let margin: CGFloat = geo.size.width < 860 ? 24 : 55
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text("Scheduled").font(.custom("Geist", size: 22).weight(.semibold))
                    Spacer()
                    PrimaryButton(label: "New task") {
                        model.editing = ScheduledTask(title: "", prompt: "", next: Date().addingTimeInterval(3600), model: model.defaultModel)
                    }.disabled(model.editing != nil)
                }
                RemovedScheduleNotice()
                if let editing = model.editing {
                    ScrollView {
                        ScheduleEditor(task: editing).id(editing.id).frame(maxWidth: 680)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else if let task = tasks.first(where: { $0.id == selection.value }) ?? tasks.first {
                    HStack(alignment: .top, spacing: geo.size.width < 860 ? 16 : 32) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Your tasks").font(Fonts.bodyStrong).frame(height: 26)
                            ScrollView {
                                LazyVStack(spacing: 4) {
                                    ForEach(tasks) { item in
                                        taskButton(item, selected: task.id == item.id)
                                    }
                                }
                            }.scrollIndicators(.hidden)
                        }.frame(width: (geo.size.width - 2 * margin) * 0.36)
                        ScrollView {
                            ScheduleRow(task: task).id(task.id)
                        }.scrollIndicators(.hidden)
                    }
                    .onAppear { selection.value = task.id }
                    .onChange(of: task.id) { selection.value = task.id }
                } else {
                    VStack(spacing: 8) {
                        Text("Nothing scheduled").font(Fonts.bodyStrong)
                        Text("Ask any model to remind you, or add a task here.")
                            .font(Fonts.small).foregroundStyle(Palette.text2)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                RunWhenClosedRow()
            }
            .padding(.horizontal, margin).padding(.top, geo.size.height < 660 ? 24 : 36).padding(.bottom, 24)
        }.font(Fonts.panel).foregroundStyle(Palette.text).background(Palette.bg)
        .onChange(of: model.editing?.id) { old, new in
            if new == nil, model.schedules.contains(where: { $0.id == old }) { selection.value = old }
        }
    }

    private func taskButton(_ item: ScheduledTask, selected: Bool) -> some View {
        Button { selection.value = item.id } label: {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text(item.title).font(Fonts.panel.weight(.medium))
                    Text(item.summary).font(Fonts.small).foregroundStyle(Palette.text2)
                }.lineLimit(1)
                Spacer(minLength: 0)
                Text(item.statusLabel).font(Fonts.small)
                    .foregroundStyle(selected && item.on ? Palette.accent : Palette.text2)
                    .padding(.horizontal, 8).frame(height: 26)
                    .background(selected && item.on ? Palette.accentSoft : .clear, in: RoundedRectangle(cornerRadius: 7))
                    .fixedSize()
            }.padding(.horizontal, 12).frame(height: 60)
                .background(selected || hover.value == item.id ? Palette.surface2 : .clear, in: RoundedRectangle(cornerRadius: 9))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : []).onHover { inside in
            if inside { hover.value = item.id }
            else if hover.value == item.id { hover.value = nil }
        }
    }
}

/// Whether tasks still run when Harness is closed.
private struct RunWhenClosedRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 0) {
                Text("Run tasks when Meldryn is closed").font(Fonts.smallStrong).foregroundStyle(Palette.text)
                Text(model.runWhenClosed ? "Meldryn opens in the background at a task’s time, runs it, and closes again."
                     : "Tasks wait until you open Meldryn.")
                    .font(Fonts.small).foregroundStyle(Palette.text2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Switch(on: Binding(get: { model.runWhenClosed }, set: { model.runWhenClosed = $0 }))
        }
        .padding(.top, 14).overlay(alignment: .top) { Rectangle().fill(Palette.border).frame(height: 1) }
    }
}

/// Make or change a task: title, what to do (empty = just remind me), when, how often, which model.
private struct ScheduleEditor: View {
    @Environment(AppModel.self) private var model
    @StateObject private var t: Box<ScheduledTask>
    private let isNew: Bool
    private let original: ScheduledTask

    init(task: ScheduledTask) {
        original = task
        _t = StateObject(wrappedValue: Box(task))
        isNew = !AppModel.shared.schedules.contains { $0.id == task.id }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(isNew ? "New task" : "Edit task").font(Fonts.bodyStrong).foregroundStyle(Palette.text)
            field("Title") {
                TextField("Morning brief", text: $t.value.title).textFieldStyle(.plain).font(Fonts.small).foregroundStyle(Palette.text)
            }
            if original.reminderChat == nil {
                field(original.chat == nil ? "What to do (leave empty for a plain reminder)" : "What to check") {
                    TextField("Summarise my unread email and list what needs a reply", text: Binding(get: { t.value.prompt ?? "" }, set: { t.value.prompt = $0 }), axis: .vertical)
                        .textFieldStyle(.plain).font(Fonts.small).foregroundStyle(Palette.text).lineLimit(2...6)
                }
            }
            HStack {
                Text("Next time").foregroundStyle(Palette.text2)
                Spacer()
                DatePicker("Next time", selection: $t.value.next).labelsHidden().datePickerStyle(.field)
            }
            HStack {
                Text("Repeat").foregroundStyle(Palette.text2)
                Spacer()
                ChoiceButton(label: "Repeat", options: ScheduledTask.Repeat.allCases.map { ($0.name, $0) },
                             selected: t.value.repeats, width: 190) { t.value.repeats = $0 }
            }
            if !t.value.isReminder && original.chat == nil && original.reminderChat == nil {
                HStack {
                    Text("Model").foregroundStyle(Palette.text2)
                    Spacer()
                    ChoiceButton(label: "Model", options: (ModelChoice.claude + ModelChoice.gpt + ModelChoice.grok).map { ($0.name, $0.id) },
                                 selected: t.value.model, fallback: ModelChoice.displayName(nil, fallback: t.value.model), width: 190) { t.value.model = $0 }
                }
            }
            HStack(spacing: 8) {
                Spacer()
                SecondaryButton(label: "Cancel") { model.editing = nil }
                PrimaryButton(label: isNew ? "Add" : "Save") {
                    var v = t.value
                    v.title = v.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !v.title.isEmpty else { return }
                    guard original.chat == nil || !v.isReminder else { return }
                    if isNew { model.addSchedule(v) }
                    else if var current = model.schedules.first(where: { $0.id == original.id }) {
                        current.apply(v, original: original)
                        model.updateSchedule(current)
                    }
                    model.editing = nil
                }
                .disabled((original.chat != nil && t.value.isReminder) || t.value.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.border))
    }

    private func field<C: View>(_ label: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(Fonts.small).foregroundStyle(Palette.text2)
            c().padding(.horizontal, 10).padding(.vertical, 8).frame(minHeight: 34)
                .background(Palette.bg, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.borderStrong))
        }
    }
}
