import SwiftUI

@MainActor enum Sharing {
    static let usage = "shareUsageV1"
    static let crashes = "shareCrashesV1"
    static let asked = "sharingInvitationSeenV1"
    static var available: Bool { PostHogEndpoint.current != nil && !CommandLine.arguments.contains("--wake") }

    static func start() {
        guard available else { return }
        Telemetry.configure(enabled: UserDefaults.standard.bool(forKey: usage))
        CrashReporting.update(enabled: UserDefaults.standard.bool(forKey: crashes))
    }

    static func startUsage(reset: Bool = false) {
        guard available else { return }
        Telemetry.configure(enabled: true, reset: reset)
        Telemetry.record(.activeDay)
        if AppModel.shared.showSetup && !Accounts.shared.addingAccount { Telemetry.record(.setupStarted) }
        for provider in Accounts.shared.connected { Telemetry.record(.providerConnected, providers: [provider]) }
    }
}

struct PrivacyPreferencesView: View {
    @AppStorage(Sharing.usage) private var usage = false
    @AppStorage(Sharing.crashes) private var crashes = false
    @AppStorage(Sharing.asked) private var asked = false
    @StateObject private var confirmation = Box(false)

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Help improve Meldryn").font(Fonts.bodyStrong)
            Text("Both choices are optional. Your conversations, files and account details stay out of these reports.")
                .font(Fonts.panel).foregroundStyle(Palette.text2).fixedSize(horizontal: false, vertical: true)
            SettingsCard {
                PreferenceSwitch(title: "Share usage", detail: "Feature counts, model choices, token totals, timing and error categories. A random ID measures return visits.", on: Binding(get: { usage }, set: { enabled in
                    asked = true
                    usage = enabled
                    if enabled { Sharing.startUsage() }
                    else { Telemetry.configure(enabled: false) }
                }))
                Divider()
                PreferenceSwitch(title: "Share crash reports", detail: "Send the crash type, app build and code locations on the next launch when a Mac crash report is available.", on: Binding(get: { crashes }, set: { enabled in
                    asked = true
                    crashes = enabled
                    CrashReporting.update(enabled: enabled)
                }))
            }.disabled(!Sharing.available)
            if Sharing.available {
                Text("Reports go to PostHog \(PostHogEndpoint.current?.url.host == "eu.i.posthog.com" ? "EU" : "US"). Turning sharing off clears pending reports. Previously sent data remains separate from your account.")
                    .font(Fonts.small).foregroundStyle(Palette.text2).fixedSize(horizontal: false, vertical: true)
                if usage {
                    Button("Reset usage ID…") { confirmation.value = true }.buttonStyle(QuietActionStyle())
                        .alert("Reset your usage ID?", isPresented: $confirmation.value) {
                            Button("Cancel", role: .cancel) {}
                            Button("Reset ID") { Sharing.startUsage(reset: true) }
                        } message: { Text("This clears unsent usage and starts a new identity. It won’t delete previously sent data.") }
                }
            } else {
                Text("Sharing is unavailable in this build. Nothing is sent.").font(Fonts.small).foregroundStyle(Palette.text2)
            }
        }
    }
}

/// A one-time invitation, with no default consent and no blocking setup step.
struct SharingInvitation: View {
    @AppStorage(Sharing.asked) private var asked = false
    @StateObject private var showing = Box(false)
    var body: some View {
        if Sharing.available && (!asked || showing.value) {
            HStack(spacing: 10) {
                Image(systemName: "hand.raised").foregroundStyle(Palette.text2)
                Text("Help improve Meldryn?").font(Fonts.panel).foregroundStyle(Palette.text)
                Spacer(minLength: 6)
                Button("Review options") { showing.value = true }.buttonStyle(QuietActionStyle())
                Button { asked = true } label: {
                    Image(systemName: "xmark").frame(width: 24, height: 24).foregroundStyle(Palette.text2)
                }.buttonStyle(.plain).accessibilityLabel("Keep sharing off").help("Keep sharing off")
            }.padding(.horizontal, 12).padding(.vertical, 6)
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: 10))
                .sheet(isPresented: $showing.value, onDismiss: { asked = true }) {
                    VStack(alignment: .trailing, spacing: 18) {
                        PrivacyPreferencesView()
                        PrimaryButton(label: "Done") { showing.value = false }
                    }.padding(24).frame(width: 520).background(Palette.bg)
                }
        }
    }
}
