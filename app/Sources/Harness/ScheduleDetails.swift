import SwiftUI

struct RemovedScheduleNotice: View {
    @Environment(AppModel.self) private var model
    var session: UUID?

    var body: some View {
        if let task = Workspace.shared.removedTask, session == nil || task.chat == session {
            HStack {
                Text("Removed “\(task.title)”").lineLimit(1)
                Spacer()
                Button("Undo") { model.undoRemoveSchedule() }.foregroundStyle(Palette.accent)
                Button { Workspace.shared.removedTask = nil } label: {
                    Image(systemName: "xmark").frame(width: 24, height: 24)
                }.accessibilityLabel("Dismiss")
            }.buttonStyle(.plain).font(Fonts.smallStrong).foregroundStyle(Palette.text)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(Palette.surface2, in: RoundedRectangle(cornerRadius: 10))
        }
    }
}

extension ScheduledTask {
    var summary: String {
        let mode = isReminder ? "Reminder" : chat != nil ? "Check-in" : ModelChoice.short(model)
        return "\(when) · \(mode)"
    }

    var statusLabel: String {
        if on { return "On" }
        return repeats == .once && lastRun != nil ? "Ended" : "Paused"
    }
}

struct ScheduleRow: View {
    @Environment(AppModel.self) private var model
    let task: ScheduledTask

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Text(task.title).font(Fonts.bodyStrong).lineLimit(2)
                Spacer(minLength: 0)
                Button("Edit") { model.editing = task }.buttonStyle(QuietActionStyle())
                ActionPopover(width: 204) {
                    Image(systemName: "ellipsis").foregroundStyle(Palette.text2).frame(width: 24, height: 24)
                } content: { close in
                    if task.on && task.snoozedUntil != nil {
                        MenuItem(icon: "clock", title: "Cancel snooze") {
                            close()
                            var t = task; t.snoozedUntil = nil
                            if t.next <= Date() { t.resume() }
                            model.updateSchedule(t)
                        }
                    }
                    MenuItem(icon: "trash", title: "Remove", enabled: task.history?.first?.result != .running, red: true) {
                        close()
                        model.removeSchedule(task)
                    }
                }.accessibilityLabel("Task options")
            }
            Text(task.summary + (task.folder.map { " · " + URL(fileURLWithPath: $0).lastPathComponent } ?? ""))
                .foregroundStyle(Palette.text2).lineLimit(2)
            ViewThatFits(in: .horizontal) {
                HStack { next.fixedSize(); Spacer(); controls.fixedSize() }
                VStack(alignment: .leading, spacing: 10) { next; controls }
            }
            if let s = target(task.chat ?? task.reminderChat) { link(s, task.reminderMessage) }
            Rectangle().fill(Palette.border).frame(height: 1)
            Text("Recent runs").font(Fonts.bodyStrong)
            if let history = task.history, !history.isEmpty {
                ForEach(history) { run in
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(date(run.date, sentence: true)).font(Fonts.panel.weight(.medium))
                            Text(run.result.rawValue).font(Fonts.small)
                                .foregroundStyle(run.result == .failed ? Palette.red : Palette.text2)
                        }
                        Spacer()
                        if let s = target(run.session) { link(s, run.message) }
                        else if run.session != nil { Text("Chat unavailable").font(Fonts.small).foregroundStyle(Palette.text3) }
                    }.padding(.vertical, 8).padding(.horizontal, 8)
                }
            } else {
                Text(task.lastRun.map { "Last run " + date($0) } ?? "No runs yet").foregroundStyle(Palette.text2)
            }
            if !task.on {
                Text("Editing a paused task keeps it paused.").font(Fonts.small).foregroundStyle(Palette.text2)
            }
        }
        .padding(20).foregroundStyle(Palette.text).frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.border))
    }

    private var next: some View {
        Text(task.on ? (task.snoozedUntil == nil ? "Next run " : "Snoozed until ") + date(task.effectiveNext) : task.statusLabel)
    }

    private var controls: some View {
        HStack(spacing: 8) {
            if task.on {
                SecondaryButton(label: "Snooze") { Workspace.shared.sheet = .snooze(task.id) }
            }
            SecondaryButton(label: task.on ? "Pause" : "Resume") {
                var t = task
                if t.on { t.on = false } else { t.resume() }
                model.updateSchedule(t)
            }
        }
    }

    private func date(_ d: Date, sentence: Bool = false) -> String {
        let cal = Calendar.current
        let day = cal.isDateInToday(d) ? "today" : cal.isDateInTomorrow(d) ? "tomorrow" : cal.isDateInYesterday(d) ? "yesterday" : nil
        if let day { return "\(sentence ? day.capitalized : day) at \(d.formatted(date: .omitted, time: .shortened))" }
        return d.formatted(date: .abbreviated, time: .shortened)
    }
    private func target(_ id: UUID?) -> Session? { model.sessions.first { $0.id == id } }
    private func link(_ s: Session, _ message: UUID?) -> some View {
        Button(message == nil ? "Open chat" : "Open message") {
            s.jumpTarget = message.flatMap { id in s.messages.contains(where: { $0.id == id }) ? id : nil }
            model.select(s)
        }.buttonStyle(QuietActionStyle())
    }
}

struct ScheduleTimeSheet: View {
    @Environment(AppModel.self) private var model
    let session: Session?
    let message: UUID?
    let task: UUID?
    @StateObject private var date = Box(Date().addingTimeInterval(3600))
    @StateObject private var title = Box("")
    @AppStorage("notifySchedules") private var authorized = true

    init(session: Session, message: UUID) {
        self.session = session
        self.message = message
        task = nil
    }
    init(task: UUID) {
        session = nil; message = nil; self.task = task
    }

    static var tomorrow: Date {
        let cal = Calendar.current
        let day = cal.date(byAdding: .day, value: 1, to: Date()) ?? Date().addingTimeInterval(86400)
        return cal.date(bySettingHour: 9, minute: 0, second: 0, of: day) ?? day
    }

    private var schedule: ScheduledTask? { model.schedules.first { $0.id == task && $0.on } }
    private var earliest: Date { max(Date(), schedule?.next ?? .distantPast) }
    private var valid: Bool {
        if task != nil { return schedule != nil }
        guard let session, model.sessions.contains(where: { $0.id == session.id }) else { return false }
        return session.messages.contains { $0.id == message } && !title.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(task == nil ? "Remind me" : "Snooze until").font(Fonts.title)
            if let session {
                if let item = session.messages.first(where: { $0.id == message }) {
                    Text(item.text).font(Fonts.small).foregroundStyle(Palette.text2).lineLimit(2)
                }
                TextField("Reminder title", text: $title.value).textFieldStyle(.plain)
                    .padding(10).background(Palette.bg, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.borderStrong))
            } else if let schedule {
                Text(schedule.title).lineLimit(1)
                Text("Next run \(schedule.next.formatted(date: .abbreviated, time: .shortened))").foregroundStyle(Palette.text2)
            } else { Text("This task is no longer active.") }
            HStack {
                SecondaryButton(label: "15 minutes") { date.value = earliest.addingTimeInterval(900) }
                SecondaryButton(label: "1 hour") { date.value = earliest.addingTimeInterval(3600) }
                SecondaryButton(label: "Tomorrow at 9") { date.value = Self.tomorrow }.disabled(Self.tomorrow <= earliest)
            }
            DatePicker("Date and time", selection: $date.value, displayedComponents: [.date, .hourAndMinute])
            if task == nil && (!authorized || session.flatMap { Workspace.shared.index.alerts[$0.id] }?.permits(.schedule, at: date.value) == false) {
                Text("Notifications are muted at this time.").font(Fonts.small).foregroundStyle(Palette.amber)
            } else if !model.runWhenClosed {
                Text("If Meldryn is closed, this waits until you open it.").font(Fonts.small).foregroundStyle(Palette.text2)
            }
            HStack {
                Spacer()
                SecondaryButton(label: "Cancel") { Workspace.shared.sheet = nil }
                PrimaryButton(label: task == nil ? "Add reminder" : "Snooze", action: save)
                    .disabled(!valid || date.value <= earliest)
            }
        }.onAppear {
            title.value = session?.title ?? ""
            date.value = earliest.addingTimeInterval(3600)
        }
    }

    private func save() {
        guard valid, date.value > earliest else { return }
        if let session, let message {
            model.addSchedule(.reminder(title: title.value, session: session.id, message: message, at: date.value))
        } else if var schedule {
            schedule.snoozedUntil = date.value
            model.updateSchedule(schedule)
        }
        Workspace.shared.sheet = nil
    }
}
