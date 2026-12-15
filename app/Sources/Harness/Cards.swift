import SwiftUI

/// Claude's multiple-choice question, in the chat. One question at a time ("1 of 2");
/// a single-choice question moves on as soon as you pick. Other… lets you type your own answer.
struct QuestionCard: View {
    @Environment(AppModel.self) private var model
    let session: Session
    let question: Question
    @StateObject private var step = Box(0)
    @StateObject private var picked = Box<[Int: Set<Int>]>([:])   // question → chosen options (-1 = Other)
    @StateObject private var other = Box<[Int: String]>([:])
    @FocusState private var otherFocused: Bool

    private var item: Question.Item { question.items[min(step.value, question.items.count - 1)] }
    private var last: Bool { step.value >= question.items.count - 1 }
    private var chosen: Set<Int> { picked.value[step.value] ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Avatar(provider: session.provider, size: 20)
                Text("\(session.provider.agent) has a question").font(Fonts.smallStrong).foregroundStyle(Palette.text)
                Spacer()
                if question.items.count > 1 {
                    Text("\(step.value + 1) of \(question.items.count)").font(Fonts.small).foregroundStyle(Palette.text3)
                }
            }
            Text(item.question).font(Fonts.bodyStrong).foregroundStyle(Palette.text).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(item.options.enumerated()), id: \.offset) { i, o in
                    option(i, title: o.label, detail: o.detail)
                }
                option(-1, title: "Other…", detail: "")
                if chosen.contains(-1) {
                    TextField("Type your answer", text: Binding(get: { other.value[step.value] ?? "" }, set: { other.value[step.value] = $0 }))
                        .textFieldStyle(.plain).font(Fonts.body).foregroundStyle(Palette.text)
                        .focused($otherFocused)
                        .padding(.horizontal, 12).frame(height: 36)
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.borderStrong))
                        .onSubmit { next() }
                }
            }
            HStack(spacing: 8) {
                if item.multi || chosen.contains(-1) || question.items.count > 1 {
                    PrimaryButton(label: last ? (question.items.count > 1 ? "Send answers" : "Send") : "Next") { next() }
                        .disabled(chosen.isEmpty)
                        .keyboardShortcut(.return, modifiers: .command)
                }
                if step.value > 0 { GhostButton(label: "Back") { step.value -= 1 } }
                Spacer()
                GhostButton(label: "Skip") { picked.value[step.value] = []; advance() }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.accent))
    }

    private func option(_ i: Int, title: String, detail: String) -> some View {
        let on = chosen.contains(i)
        return Button {
            var set = chosen
            if item.multi { if on { set.remove(i) } else { set.insert(i) } } else { set = [i] }
            picked.value[step.value] = set
            if i == -1 { otherFocused = true }
            // One choice, one question: picking is answering.
            else if !item.multi && question.items.count == 1 { next() }
        } label: {
            HStack(alignment: .top, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: item.multi ? 4 : 8)
                        .fill(on ? Palette.accentFill : .clear)
                        .overlay(RoundedRectangle(cornerRadius: item.multi ? 4 : 8).strokeBorder(on ? .clear : Palette.borderStrong, lineWidth: 1.5))
                    if on {
                        if item.multi { Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Palette.onColor) }
                        else { Circle().fill(Palette.onColor).frame(width: 6, height: 6) }
                    }
                }
                .frame(width: 16, height: 16).padding(.top, 2)
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).font(Fonts.bodyStrong).foregroundStyle(Palette.text)
                    if !detail.isEmpty {
                        Text(detail).font(Fonts.small).foregroundStyle(Palette.text2).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(on ? Palette.accentSoft : .clear, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(on ? Palette.accent : Palette.border))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func next() {
        guard !chosen.isEmpty else { return }
        advance()
    }

    private func advance() {
        if !last { step.value += 1; return }
        var answers: [String: String] = [:]
        for (qi, q) in question.items.enumerated() {
            let set = picked.value[qi] ?? []
            var labels = set.filter { $0 >= 0 }.sorted().map { q.options[$0].label }
            if set.contains(-1), let typed = other.value[qi]?.trimmingCharacters(in: .whitespacesAndNewlines), !typed.isEmpty { labels.append(typed) }
            answers[q.question] = labels.isEmpty ? "No preference" : labels.joined(separator: ", ")
        }
        model.answer(question, in: session, answers: answers)
    }
}

/// Claude's finished plan, in full. Approve and start (choosing how much it may then do alone),
/// or send it back: Keep planning, or type what to change.
struct PlanCard: View {
    @Environment(AppModel.self) private var model
    let session: Session
    let plan: PlanRequest
    @StateObject private var then = Box(Access.ask)
    @StateObject private var change = Box("")
    @StateObject private var menu = Box(false)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Avatar(provider: session.provider, size: 20)
                Text("\(session.provider.agent)’s plan").font(Fonts.smallStrong).foregroundStyle(Palette.text)
                Spacer()
                Text("Plan only").font(Fonts.small).foregroundStyle(Palette.text3)
            }
            MarkdownView(text: plan.plan)
                .padding(12)
                .background(Palette.bg, in: RoundedRectangle(cornerRadius: 8))
            HStack(spacing: 8) {
                PrimaryButton(label: "Approve and start") { model.answer(plan, in: session, approve: true, then: then.value) }
                    .keyboardShortcut(.return, modifiers: .command)
                Button { menu.value.toggle() } label: {
                    HStack(spacing: 8) {
                        Text("then: \(then.value.name)").font(Fonts.small).foregroundStyle(Palette.text2)
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Palette.text2)
                    }
                    .padding(.horizontal, 12).frame(height: 32)
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.borderStrong))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .popover(isPresented: $menu.value, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach([Access.ask, .acceptEdits, .auto], id: \.self) { a in
                            Button { then.value = a; menu.value = false } label: {
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 0) {
                                        Text(a.name).font(Fonts.smallStrong).foregroundStyle(Palette.text)
                                        Text(a.hint).font(Fonts.small).foregroundStyle(Palette.text2)
                                    }
                                    Spacer()
                                    if then.value == a { Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.accent) }
                                }
                                .padding(.horizontal, 12).padding(.vertical, 8)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(4).frame(width: 300).background(Palette.surface)
                }
                Spacer()
                GhostButton(label: "Keep planning") { model.answer(plan, in: session, approve: false) }
            }
            TextField("Or say what to change, and press Return", text: $change.value)
                .textFieldStyle(.plain).font(Fonts.small).foregroundStyle(Palette.text)
                .padding(.horizontal, 12).frame(height: 36)
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.border))
                .onSubmit {
                    let note = change.value.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !note.isEmpty else { return }
                    model.answer(plan, in: session, approve: false, note: note)
                }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.accent))
        .onAppear { then.value = session.access == .plan ? .ask : session.access }
    }
}
