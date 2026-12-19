import SwiftUI

struct ShareSheet: View {
    let sharing: ChatSharing
    @Environment(\.colorScheme) private var scheme

    private var title: String {
        switch sharing.phase {
        case .confirming, .revoking: "Stop sharing?"
        case .failed: sharing.failureTitle
        default: "Share entire chat"
        }
    }

    private var busy: Bool {
        switch sharing.phase {
        case .checking, .creating, .revoking: true
        default: false
        }
    }

    private var width: CGFloat {
        switch sharing.phase {
        case .preview, .creating: 576
        case .ready, .checking: 474
        default: 410
        }
    }

    private func dismiss() {
        guard !busy else { return }
        if sharing.phase == .confirming { sharing.cancelStop() }
        else { sharing.close() }
    }

    var body: some View {
        ZStack {
            Color.black.opacity(scheme == .dark ? 0.60 : 0.26)
                .onTapGesture { dismiss() }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 8) {
                    Text(title).font(.custom("Geist", size: 18).weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button(action: dismiss) {
                        Image(systemName: "xmark").font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Palette.text2)
                            .frame(width: 28, height: 28).contentShape(Rectangle())
                    }
                    .keyboardShortcut(.cancelAction).accessibilityLabel("Close").disabled(busy)
                }
                switch sharing.phase {
                case .preview, .creating:
                    preview
                case .ready:
                    link
                case .checking:
                    progress("Checking link…")
                case .confirming, .revoking:
                    confirmation
                case .failed:
                    failure
                }
            }
            .padding(.horizontal, 22).padding(.vertical, 20)
            .frame(maxWidth: width)
            .font(Fonts.panel).foregroundStyle(Palette.text).buttonStyle(.plain)
            .background {
                RoundedRectangle(cornerRadius: 17).fill(Palette.surface)
                    .shadow(color: .black.opacity(0.2), radius: 18, y: 12)
            }
            .overlay(RoundedRectangle(cornerRadius: 17).strokeBorder(Palette.borderStrong).allowsHitTesting(false))
            .contentShape(Rectangle())
            .focusSection()
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
            .padding(16)
        }
    }

    @ViewBuilder private var preview: some View {
        HStack(spacing: 8) {
            Image(systemName: "globe").foregroundStyle(Palette.text2).accessibilityHidden(true)
            Text("Anyone with the link can read the entire conversation up to now.")
                .foregroundStyle(Palette.reading)
        }.frame(minHeight: 20)
        ShareTranscript(snapshot: sharing.snapshot)
            .textSelection(.disabled)
        HStack(spacing: 8) {
            Text("Attachments, tool logs and later messages stay private.").font(Fonts.small).foregroundStyle(Palette.text2)
            Spacer()
            if busy {
                progress("Creating link…")
            } else {
                PrimaryButton(label: "Create link", fill: true, action: sharing.create)
                    .frame(width: 90)
                    .disabled(sharing.snapshot.messages.isEmpty)
            }
        }.frame(minHeight: 34)
    }

    @ViewBuilder private var link: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: sharing.sharedTitle).font(Fonts.bodyStrong)
                .lineLimit(2).frame(minHeight: 20).help(sharing.sharedTitle)
            Text(sharing.sharedCount == 1 ? "Anyone with the link can read this message." :
                    "Anyone with the link can read these \(sharing.sharedCount) messages.")
                .foregroundStyle(Palette.text2).frame(minHeight: 20)
        }
        if let url = sharing.url {
            HStack(spacing: 8) {
                Image(systemName: "link").foregroundStyle(Palette.text2).accessibilityHidden(true)
                Text(verbatim: String(url.absoluteString.trimmingPrefix("https://")))
                    .lineLimit(1).truncationMode(.middle).foregroundStyle(Palette.reading)
                    .help(url.absoluteString).accessibilityLabel(url.absoluteString)
                Spacer(minLength: 0)
                Button(action: sharing.copy) {
                    HStack(spacing: 6) {
                        Image(systemName: sharing.copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 12, weight: .medium)).accessibilityHidden(true)
                        Text(sharing.copied ? "Copied" : "Copy link").font(Fonts.panel.weight(.medium))
                    }
                    .foregroundStyle(sharing.copied ? Palette.green : Palette.onColor)
                    .frame(width: 94, height: 32)
                    .background(sharing.copied ? Palette.green.opacity(0.12) : Palette.accentFill,
                                in: RoundedRectangle(cornerRadius: 7))
                    .contentShape(Rectangle())
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(.leading, 14).padding(.trailing, 8).frame(height: 48)
            .background(Palette.bg, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.border).allowsHitTesting(false))
        }
        HStack {
            Button(action: sharing.open) {
                HStack(spacing: 5) {
                    Text("View shared chat")
                    Image(systemName: "arrow.up.right").font(.system(size: 10)).accessibilityHidden(true)
                }
            }.disabled(sharing.url == nil)
            Spacer()
            Button("Stop sharing", action: sharing.confirmStop).foregroundStyle(Palette.red)
        }.font(Fonts.panel.weight(.medium)).frame(minHeight: 30)
    }

    @ViewBuilder private var confirmation: some View {
        detail("The link will stop working. Your chat stays on this Mac. Anyone who saved a copy will still have it.")
        HStack(spacing: 8) {
            Spacer()
            if busy {
                progress("Stopping sharing…")
            } else {
                cancel("Cancel")
                DangerButton(label: "Stop sharing", action: sharing.stop)
            }
        }.frame(minHeight: 34)
    }

    @ViewBuilder private var failure: some View {
        detail(sharing.failureMessage)
        HStack(spacing: 8) {
            if sharing.canStop {
                Button("Stop sharing", action: sharing.confirmStop)
                    .font(Fonts.panel.weight(.medium)).foregroundStyle(Palette.red)
            }
            Spacer()
            cancel(sharing.canRetry ? "Cancel" : "Close")
            if sharing.canRetry {
                PrimaryButton(label: "Try again", action: sharing.retry)
            }
        }.frame(minHeight: 34)
    }

    private func cancel(_ label: String) -> some View {
        Button(action: dismiss) {
            Text(label).font(Fonts.smallStrong).padding(.horizontal, 14).frame(height: 28)
                .background(Palette.surface2, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }
    }

    private func detail(_ text: String) -> some View {
        Text(text).font(Fonts.body).lineHeight(14, 22).foregroundStyle(Palette.reading)
            .fixedSize(horizontal: false, vertical: true).padding(.vertical, 2)
    }

    private func progress(_ label: String) -> some View {
        HStack(spacing: 8) {
            Spinner().accessibilityHidden(true)
            Text(label).foregroundStyle(Palette.text2)
        }.frame(minHeight: 28)
    }
}

private struct ShareTranscript: View {
    let snapshot: ShareSnapshot
    @StateObject private var height = Box<CGFloat>(407)
    @FocusState private var focused: Bool
    @AppStorage("showKeyboardFocus") private var showKeyboardFocus = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 6) {
                    Text(verbatim: snapshot.title).font(.custom("Geist", size: 15).weight(.medium))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Text(snapshot.messages.count == 1 ? "1 message" : "\(snapshot.messages.count) messages")
                        .font(Fonts.small).foregroundStyle(Palette.text3).fixedSize()
                }.frame(minHeight: 22)
                Rectangle().fill(Palette.border).frame(height: 1)
                LazyVStack(alignment: .leading, spacing: 15) {
                    ForEach(snapshot.messages.indices, id: \.self) { index in
                        row(snapshot.messages[index])
                    }
                }
            }
            .padding(.horizontal, 21).padding(.vertical, 18)
            .background(GeometryReader { bounds in
                Color.clear.onChange(of: min(407, bounds.size.height), initial: true) { _, value in
                    if value > 0 { height.value = value }
                }
            })
        }
        .frame(maxHeight: height.value)
        .scrollBounceBehavior(.basedOnSize)
        .focusable().focusEffectDisabled(!showKeyboardFocus).focused($focused)
        .onAppear { focused = true }
        .background(Palette.bg)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.border).allowsHitTesting(false))
    }

    @ViewBuilder private func row(_ message: ShareSnapshot.Message) -> some View {
        let text = Text(verbatim: message.text).font(Fonts.panel).lineHeight(13, 20)
            .fixedSize(horizontal: false, vertical: true).padding(.vertical, 1)
        switch message.author {
        case .user:
            text.padding(.horizontal, 12).padding(.vertical, 7)
                .background(Palette.surface2, in: RoundedRectangle(cornerRadius: 9))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .accessibilityLabel("You, \(message.text)")
        case .assistant:
            HStack(alignment: .top, spacing: 9) {
                if let provider = message.provider {
                    Avatar(provider: provider, size: 20).accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(verbatim: message.model ?? "Assistant").font(Fonts.panel.weight(.medium))
                            .foregroundStyle(message.provider?.tint ?? Palette.text)
                        if let role = message.role {
                            Text(verbatim: role).font(Fonts.small).foregroundStyle(Palette.text3)
                        }
                    }.frame(minHeight: 20)
                    text.foregroundStyle(Palette.reading)
                }
            }.accessibilityElement(children: .combine)
        }
    }
}
