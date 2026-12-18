import SwiftUI

// Check-ins: a schedule that runs in the chat it came from. The model looks again on a timer, with the
// conversation and its tools, and only speaks when something is new; a quiet look leaves no trace but
// "last 10:45, nothing new" on the bar over the chat.

extension AppModel {
    static let nothingNew = "NOTHING NEW"

    /// Sends the check-in's look into its chat, marked so it shows as a small label, not your message.
    func checkIn(_ t: ScheduledTask, in s: Session) {
        s.checkInWasUnread = s.unread
        let text = """
        [Check-in, \(t.repeats.name.lowercased())] \(t.prompt ?? t.title)
        Look again now. If nothing is new since your last check-in, reply with only \(Self.nothingNew). If something is new, say what, and do what was asked.
        """
        send(text, in: s, files: [])
        if let i = s.messages.lastIndex(where: { $0.author == .you }) { s.messages[i].checkIn = t.id }
    }

    /// After a reply: a quiet check-in goes away; one with news stays and notifies you.
    func checkInEnded(_ s: Session, error: String?, stopped: Bool) {
        guard let yi = s.messages.lastIndex(where: { $0.author == .you }), let id = s.messages[yi].checkIn,
              let r = s.messages.last, r.author == .claude, s.messages.index(after: yi) <= s.messages.count - 1 else { return }
        let words = r.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let quiet = error == nil && !stopped && words.uppercased().hasPrefix(Self.nothingNew) && words.count < 40 && (r.steps ?? []).allSatisfy { $0.kind != .edit }
        if let k = schedules.firstIndex(where: { $0.id == id }) {
            schedules[k].lastNew = !quiet
            if schedules[k].history?.first?.session == s.id {
                schedules[k].history?[0].result = quiet ? .quiet : stopped ? .stopped : error == nil ? .finished : .failed
                schedules[k].history?[0].message = quiet ? nil : r.id
            }
            saveSchedules()
        }
        if quiet {
            for reply in s.messages[yi...] where reply.author == .claude { s.retainUsage(reply) }
            s.messages.removeSubrange(yi...)
            s.unread = s.checkInWasUnread
        } else if selectedId != s.id || !NSApp.isActive {
            let title = schedules.first { $0.id == id }?.title ?? s.title
            notify(title: title, body: error == nil ? "Check-in complete" : "Check-in failed", session: s.id, message: r.id, kind: .schedule)
            s.unread = selectedId != s.id
        }
    }

    func checkNow(_ t: ScheduledTask) {
        guard let i = schedules.firstIndex(where: { $0.id == t.id }) else { return }
        let current = schedules[i]
        guard current.on, !current.isReminder, current.history?.first?.result != .running,
              let s = sessions.first(where: { $0.id == current.chat }), canCheckIn(s) else { return }
        let now = Date()
        schedules[i].record(ScheduleRun(date: now, session: s.id, result: .running))
        if current.effectiveNext > now {
            schedules[i].next = current.next
            schedules[i].snoozedUntil = current.snoozedUntil
            schedules[i].on = current.on
        }
        saveSchedules()
        checkIn(current, in: s)
    }
}

/// The offer in a reply: what it will check, how often, and Add.
struct CheckInOffer: View {
    @Environment(AppModel.self) private var model
    let spec: ScheduleSpec
    @StateObject private var every = Box<ScheduledTask.Repeat?>(nil)

    var body: some View {
        let added = model.schedules.contains { $0.source == spec.raw }
        let pick = every.value ?? ([.every15, .every30, .hourly].contains(spec.repeats) ? spec.repeats : .every15)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.clockwise").font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.text)
                Text("Check-in").font(Fonts.smallStrong).foregroundStyle(Palette.text)
                Text("in this chat").font(Fonts.small).foregroundStyle(Palette.text3)
                Spacer()
                Text(spec.title).font(Fonts.small).foregroundStyle(Palette.text2).lineLimit(1)
            }
            if let p = spec.prompt {
                Text(p).font(Fonts.panel).foregroundStyle(Palette.reading).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                if added {
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.green)
                    Text("Added · \(pick.name.lowercased())").font(Fonts.smallStrong).foregroundStyle(Palette.text)
                } else {
                    HStack(spacing: 2) {
                        ForEach([ScheduledTask.Repeat.every15, .every30, .hourly], id: \.self) { r in
                            Button { every.value = r } label: {
                                Text(r == .hourly ? "1 hour" : r == .every15 ? "15 min" : "30 min").font(Fonts.smallStrong)
                                    .foregroundStyle(r == pick ? Palette.text : Palette.text2)
                                    .padding(.horizontal, 8).frame(height: 24)
                                    .background(r == pick ? Palette.surface : .clear, in: RoundedRectangle(cornerRadius: 6))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(2).background(Palette.surface2, in: RoundedRectangle(cornerRadius: 8))
                    Spacer()
                    PrimaryButton(label: "Add check-in") { add(pick) }
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(added ? Palette.border : Palette.accent))
    }

    private func add(_ r: ScheduledTask.Repeat) {
        guard let s = model.selected else { return }
        var t = ScheduledTask(title: spec.title, prompt: spec.prompt, next: Date(), repeats: r, model: s.model, folder: s.folder.path, source: spec.raw)
        t.chat = s.id
        t.next = t.following(after: Date()) ?? Date().addingTimeInterval(900)
        model.addSchedule(t)
    }
}

/// One line over the chat while a check-in is on: how often, the last look, and its controls.
struct CheckInBar: View {
    @Environment(AppModel.self) private var model
    let session: Session

    var body: some View {
        let mine = model.schedules.filter { $0.chat == session.id }
        if !mine.isEmpty || Workspace.shared.removedTask?.chat == session.id {
            VStack(spacing: 6) {
                RemovedScheduleNotice(session: session.id)
                ForEach(mine) { t in row(t) }
            }
            .frame(maxWidth: 720)
            .padding(.horizontal, 24).padding(.top, 8)
            .frame(maxWidth: .infinity)
        }
    }

    private func row(_ t: ScheduledTask) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.clockwise").font(.system(size: 11, weight: .semibold)).foregroundStyle(t.on ? Palette.accent : Palette.text3)
            Text(t.title).font(Fonts.smallStrong).foregroundStyle(Palette.text).lineLimit(1)
            Text("· " + status(t)).font(Fonts.small).foregroundStyle(Palette.text3).lineLimit(1)
            Spacer(minLength: 8)
            if t.on {
                link("Check now", Palette.accent) { model.checkNow(t) }.disabled(!model.canCheckIn(session))
                Button { Workspace.shared.sheet = .snooze(t.id) } label: { Image(systemName: "clock") }
                    .buttonStyle(.plain).help("Snooze…").accessibilityLabel("Snooze")
                link("Pause", Palette.text2) { var c = t; c.on = false; model.updateSchedule(c) }
            } else {
                link("Resume", Palette.accent) {
                    var c = t; c.resume(); model.updateSchedule(c)
                }
            }
            link("Stop", Palette.text2) { model.removeSchedule(t) }.disabled(t.history?.first?.result == .running).help("Stop checking and remove it")
        }
        .padding(.horizontal, 12).frame(height: 32)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.border))
    }

    private func status(_ t: ScheduledTask) -> String {
        let every = t.repeats.name.lowercased()
        guard t.on else { return "\(every) · paused" }
        let last = t.lastRun.map { "last \($0.formatted(date: .omitted, time: .shortened))" + (t.lastNew == false ? ", nothing new" : "") }
        let next = "next \(t.effectiveNext.formatted(date: Calendar.current.isDateInToday(t.effectiveNext) ? .omitted : .abbreviated, time: .shortened))"
        return [every, last, next].compactMap { $0 }.joined(separator: " · ")
    }

    private func link(_ label: String, _ color: Color, _ action: @escaping () -> Void) -> some View {
        Button(label, action: action).buttonStyle(.plain).font(Fonts.smallStrong).foregroundStyle(color)
    }
}

/// Where a check-in looked: a small label instead of the prompt it sent.
struct CheckInLabel: View {
    @Environment(AppModel.self) private var model
    let message: ChatMessage
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.clockwise").font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.text3)
            Text("Check-in · \(message.date.formatted(date: .omitted, time: .shortened))").font(Fonts.smallStrong).foregroundStyle(Palette.text3)
            if let t = model.schedules.first(where: { $0.id == message.checkIn }) {
                Text(t.title).font(Fonts.small).foregroundStyle(Palette.text3).lineLimit(1)
            }
        }
    }
}
