import SwiftUI

/// When a plan runs out: whose, which limit, and when it's back, instead of the tool's own error words.
enum PlanLimit {
    /// Whether a tool's error means the plan is used up (not just busy for a moment, and not a too-long reply).
    static func hit(_ error: String) -> Bool {
        error.range(of: #"usage balance exhausted|payment required|status 402|usage ?limit|(hit|reached) your [\w\- ]*limit|limit reached|quota exceeded|insufficient[ _](quota|credits?|balance)|out of (extra )?(usage|credits)"#,
                    options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// The limit that's used up: its name and when it resets. With both full, the one that keeps you waiting longest.
    static func full(_ u: Usage?, now: Date = Date()) -> (name: String, until: Date)? {
        var out: [(name: String, until: Date)] = []
        if let used = u?.fiveHour, used >= 0.995, let at = u?.fiveHourResets, at > now { out.append(("5-hour", at)) }
        if let used = u?.weekly, used >= 0.995, let at = u?.weeklyResets, at > now { out.append(("weekly", at)) }
        return out.max { $0.until < $1.until }
    }

    /// "9:54 PM", "tomorrow at 9:54 PM", "Friday at 9:54 PM"
    static func when(_ d: Date, now: Date = Date()) -> String {
        let time = d.formatted(date: .omitted, time: .shortened), cal = Calendar.current
        if cal.isDate(d, inSameDayAs: now) { return time }
        if let next = cal.date(byAdding: .day, value: 1, to: now), cal.isDate(d, inSameDayAs: next) { return "tomorrow at \(time)" }
        let far = d.timeIntervalSince(now) > 6 * 86400
        return (far ? d.formatted(.dateTime.day().month()) : d.formatted(.dateTime.weekday(.wide))) + " at \(time)"
    }

    static func title(_ p: Provider, _ which: String?, back: Bool = false) -> String { "\(p.name)’s \(which.map { $0 + " " } ?? "")limit \(back ? "was" : "is") used up" }
}

extension AppModel {
    /// Marks a reply that failed because the plan ran out. If the reset time isn't known yet, it's read from the tool.
    func noteLimit(_ id: UUID, in s: Session) {
        guard let i = s.messages.firstIndex(where: { $0.id == id }), let e = s.messages[i].error, PlanLimit.hit(e) else { return }
        let p = s.messages[i].provider
        func fill() -> Bool {
            guard let i = s.messages.firstIndex(where: { $0.id == id }), let f = PlanLimit.full(usage(for: p)) else { return false }
            s.messages[i].limit = f.name; s.messages[i].limitUntil = f.until
            return true
        }
        s.messages[i].limit = ""
        guard !fill() else { return }
        refreshLimits(force: true)
        for wait in [4.0, 12, 26] {
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self, weak s] in
                guard let self, let s, s.messages.first(where: { $0.id == id })?.limitUntil == nil, fill() else { return }
                self.save(s)
            }
        }
    }

    /// Who could answer instead: others in the chat first, then each company's everyday model you're signed in to.
    func standIns(for p: Provider, in s: Session) -> [String] {
        var out = s.members.filter { !$0.once }.map(\.model)
        for q in [Provider.claude, .openai, .grok] where !out.contains(where: { Provider.of($0) == q }) && Accounts.shared.byProvider[q]?.signedIn != false {
            out.append(ModelChoice.everyday(q))
        }
        var seen = Set<Provider>()
        return Array(out.filter { Provider.of($0) != p && !s.covered.contains(Provider.of($0)) && PlanLimit.full(usage(for: Provider.of($0))) == nil && seen.insert(Provider.of($0)).inserted }.prefix(2))
    }
}

/// In place of a reply the plan had no room for: when it's back, and who can answer now.
struct LimitCard: View {
    @Environment(AppModel.self) private var model
    let message: ChatMessage
    let latest: Bool
    let retry: () -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            let back = message.limitUntil.map { $0 <= ctx.date } ?? false
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: back ? "checkmark.circle" : "clock").font(.system(size: 12, weight: .medium))
                        .foregroundStyle(back ? Palette.green : Palette.amber).frame(width: 16, height: 18)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(PlanLimit.title(message.provider, message.limit?.nilIfEmpty, back: back)).font(Fonts.panel.weight(.medium)).foregroundStyle(Palette.text)
                        Text(back ? "It has reset, so you can ask again." : message.limitUntil.map { "It’s back " + (Calendar.current.isDateInToday($0) ? "at " : "") + PlanLimit.when($0, now: ctx.date) + "." }
                             ?? "It will answer again once your plan resets.")
                            .font(Fonts.small).foregroundStyle(Palette.text2)
                    }
                }
                if latest, let s = model.selected {
                    HStack(spacing: 8) {
                        if back || message.limitUntil == nil { SecondaryButton(label: "Try again") {
                            // In a team it goes back to the one that couldn’t answer, even if it was only asked once.
                            if s.isCollab || message.role != nil, let who = message.speaker { model.recover(message.id, with: who, in: s) } else { retry() }
                        } }
                        if !back { ForEach(model.standIns(for: message.provider, in: s), id: \.self) { id in
                            SecondaryButton(label: "Ask \(ModelChoice.short(id)) instead") { model.recover(message.id, with: id, in: s) }
                        } }
                    }
                    .padding(.leading, 24)
                }
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.border))
        }
    }
}
