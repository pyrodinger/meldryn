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

struct ScheduleRow: View {
    @Environment(AppModel.self) private var model
    let task: ScheduledTask
    @StateObject private var expanded = Box(false)

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: task.isReminder ? "bell" : task.chat == nil ? "clock" : "arrow.clockwise")
                    .foregroundStyle(task.on ? Palette.accent : Palette.text3).frame(width: 16)
                VStack(alignment: .leading, spacing: 4) {
                    Text(task.title).font(Fonts.bodyStrong).lineLimit(1)
                    Text(subtitle).font(Fonts.small).foregroundStyle(Palette.text2).lineLimit(1)
                }
                Spacer()
                Menu {
                    Button("Edit…") { model.editing = task }
                    if task.on {
                        Button("Snooze…") { Workspace.shared.sheet = .snooze(task.id) }
                        if task.snoozedUntil != nil {
                            Button("Cancel snooze") {
                                var t = task; t.snoozedUntil = nil
                                if t.next <= Date() { t.resume() }
                                model.updateSchedule(t)
                            }
                        }
                    }
                    Divider()
                    Button("Remove", role: .destructive) { model.removeSchedule(task) }
                        .disabled(task.history?.first?.result == .running)
                } label: { Image(systemName: "ellipsis").frame(width: 26, height: 24) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Task options")
                Switch(on: Binding(get: { task.on }, set: {
                    var t = task
                    if $0 { t.resume() } else { t.on = false }
                    model.updateSchedule(t)
                })).accessibilityLabel(task.on ? "Pause" : "Resume")
            }
            HStack(spacing: 10) {
                if task.on {
                    Text("\(task.snoozedUntil == nil ? "Next" : "Snoozed until") \(date(task.effectiveNext))")
                        .lineLimit(1).help(date(task.effectiveNext))
                } else {
                    Text(task.repeats == .once && task.lastRun != nil ? "Ended" : "Paused")
                }
                Spacer()
                if let last = task.lastRun {
                    Text("Last \(date(last))").lineLimit(1)
                }
                if let run = task.history?.first {
                    Button {
                        expanded.value.toggle()
                    } label: {
                        HStack(spacing: 6) {
                            Text(run.result.rawValue)
                            Image(systemName: expanded.value ? "chevron.up" : "chevron.down")
                                .font(.system(size: 9, weight: .medium))
                        }
                    }.buttonStyle(.plain).foregroundStyle(Palette.accent).help("Run history")
                } else if let s = target(task.chat ?? task.reminderChat) {
                    link(s, task.reminderMessage)
                }
            }.font(Fonts.small).foregroundStyle(Palette.text2)
            if expanded.value {
                Divider()
                ForEach(task.history ?? []) { run in
                    HStack {
                        Text(date(run.date)).foregroundStyle(Palette.text2)
                        Text(run.result.rawValue)
                        Spacer()
                        if let s = target(run.session) { link(s, run.message) }
                        else if run.session != nil { Text("Chat unavailable").foregroundStyle(Palette.text3) }
                    }.font(Fonts.small)
                }
            }
        }
        .padding(16).foregroundStyle(Palette.text)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.border))
    }

    private var subtitle: String {
        let mode = task.isReminder ? "Reminder" : task.chat != nil ? "Check-in" : ModelChoice.displayName(nil, fallback: task.model)
        return "\(task.when) · \(mode)"
    }
    private func date(_ d: Date) -> String {
        d.formatted(date: Calendar.current.isDateInToday(d) ? .omitted : .abbreviated, time: .shortened)
    }
    private func target(_ id: UUID?) -> Session? { model.sessions.first { $0.id == id } }
    private func link(_ s: Session, _ message: UUID?) -> some View {
        Button(message == nil ? "Open chat" : "Open message") {
            s.jumpTarget = message.flatMap { id in s.messages.contains(where: { $0.id == id }) ? id : nil }
            model.select(s)
        }.buttonStyle(.plain).foregroundStyle(Palette.accent)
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
                TextField("Reminder title", text: $title.value).textFieldStyle(.roundedBorder)
            } else if let schedule {
                Text(schedule.title).lineLimit(1)
                Text("Next run \(schedule.next.formatted(date: .abbreviated, time: .shortened))").foregroundStyle(Palette.text2)
            } else { Text("This task is no longer active.") }
            HStack {
                Button("15 minutes") { date.value = earliest.addingTimeInterval(900) }
                Button("1 hour") { date.value = earliest.addingTimeInterval(3600) }
                Button("Tomorrow at 9") { date.value = Self.tomorrow }.disabled(Self.tomorrow <= earliest)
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
