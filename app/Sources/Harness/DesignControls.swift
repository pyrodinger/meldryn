import SwiftUI

struct ChoiceTabs<Value: Equatable>: View {
    let options: [(String, Value)]
    let selected: Value
    let pick: (Value) -> Void
    @StateObject private var hovered = Box<Int?>(nil)

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options.indices, id: \.self) { i in
                let active = selected == options[i].1
                Button { pick(options[i].1) } label: {
                    Text(options[i].0).font(Fonts.small).lineLimit(1)
                        .foregroundStyle(active ? Palette.accent : hovered.value == i ? Palette.text : Palette.text2)
                        .padding(.horizontal, 10).frame(height: 28)
                        .background(active ? Palette.accentSoft : hovered.value == i ? Palette.surface2 : .clear,
                                    in: RoundedRectangle(cornerRadius: 7))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(active ? .isSelected : [])
                .onHover { hovering in
                    if hovering { hovered.value = i }
                    else if hovered.value == i { hovered.value = nil }
                }
            }
        }
    }
}

struct ChoiceButton<Value: Equatable>: View {
    let label: String
    let options: [(String, Value)]
    let selected: Value
    var fallback = "Choose…"
    var width: CGFloat? = nil
    var menuWidth: CGFloat = 216
    var quiet = false
    let pick: (Value) -> Void
    @StateObject private var open = Box(false)
    @StateObject private var hover = Box(false)

    var body: some View {
        let title = options.first(where: { $0.1 == selected })?.0 ?? fallback
        Button { open.value.toggle() } label: {
            HStack(spacing: 8) {
                Text(title).font(Fonts.small).lineLimit(1).truncationMode(.tail)
                    .frame(maxWidth: width == nil ? nil : .infinity, alignment: .leading)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .medium)).foregroundStyle(Palette.text2)
            }
            .foregroundStyle(quiet && !hover.value ? Palette.text2 : Palette.text)
            .padding(.horizontal, 10).frame(width: width, height: 28)
            .background(hover.value || open.value ? Palette.borderStrong : quiet ? .clear : Palette.surface2,
                        in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(options.isEmpty).onHover { hover.value = $0 }
        .accessibilityLabel(label).accessibilityValue(title).help(label + " · " + title)
        .popover(isPresented: $open.value) {
            ChoiceList(label: label, options: options, selected: selected, width: menuWidth) { value in
                open.value = false
                pick(value)
            }
        }
    }
}

struct ChoiceList<Value: Equatable>: View {
    let label: String
    let options: [(String, Value)]
    let selected: Value
    let width: CGFloat
    let pick: (Value) -> Void
    @FocusState private var keyboardFocus: Bool
    @StateObject private var cursor = Box<Int?>(nil)

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(Fonts.smallStrong).foregroundStyle(Palette.text2).padding(.horizontal, 8).frame(height: 24)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 1) {
                        ForEach(options.indices, id: \.self) { i in
                            let item = options[i]
                            MenuItem(title: item.0, checked: selected == item.1) { pick(item.1) }
                                .background(cursor.value == i ? Palette.accentSoft : selected == item.1 ? Palette.surface2 : .clear,
                                            in: RoundedRectangle(cornerRadius: 7))
                                .accessibilityAddTraits(selected == item.1 ? .isSelected : [])
                                .id(i)
                        }
                    }
                }
                .frame(height: min(CGFloat(options.count) * 33, 310))
                .focusable().focusEffectDisabled().focused($keyboardFocus)
                .onKeyPress(keys: [.upArrow, .downArrow, .return]) { key in
                    guard !options.isEmpty else { return .ignored }
                    let current = cursor.value ?? options.firstIndex { $0.1 == selected } ?? 0
                    if key.key == .return {
                        guard options.indices.contains(current) else { return .ignored }
                        pick(options[current].1)
                    } else {
                        let i = (current + (key.key == .upArrow ? -1 : 1) + options.count) % options.count
                        cursor.value = i
                        proxy.scrollTo(i)
                    }
                    return .handled
                }
                .onAppear {
                    keyboardFocus = true
                    if let i = options.firstIndex(where: { $0.1 == selected }) { proxy.scrollTo(i, anchor: .center) }
                }
            }
        }.padding(8).frame(width: width).background(Palette.surface)
    }
}

struct ActionPopover<Label: View, Content: View>: View {
    var width: CGFloat = 236
    @ViewBuilder let label: () -> Label
    @ViewBuilder let content: (@escaping () -> Void) -> Content
    @StateObject private var open = Box(false)

    var body: some View {
        Button { open.value.toggle() } label: { label().contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .popover(isPresented: $open.value) {
                MenuList(width: width) { content { open.value = false } }
            }
    }
}

struct QuietActionStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(Fonts.smallStrong).lineLimit(1)
            .foregroundStyle(enabled ? Palette.accent : Palette.text3)
            .opacity(configuration.isPressed ? 0.65 : 1)
            .frame(minHeight: 24).contentShape(Rectangle())
    }
}
