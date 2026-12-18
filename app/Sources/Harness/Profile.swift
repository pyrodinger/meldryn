import SwiftUI
import ImageIO
import UniformTypeIdentifiers

enum UserProfile {
    static let fallback = NSFullUserName().split(separator: " ").first.map(String.init) ?? "You"
    static var displayName: String { UserDefaults.standard.string(forKey: "profileDisplayName") ?? fallback }

    static func instructions(_ defaults: UserDefaults = .standard) -> String {
        let own = defaults.string(forKey: "instructions")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let call = defaults.string(forKey: "profileCallMe")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if call.isEmpty { return own }
        let preference = "My preferred name is \(call). Omit it unless I ask or it’s needed for clarity."
        return [own, preference].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    static func thumbnail(_ url: URL) -> Data? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 256
              ] as CFDictionary) else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }
}

struct ProfileAvatar: View {
    let size: CGFloat
    @AppStorage("profilePhoto") private var photo = Data()

    var body: some View { ProfilePicture(size: size, data: photo) }
}

private struct ProfilePicture: View {
    let size: CGFloat
    let data: Data
    var body: some View {
        ZStack {
            Circle().fill(Palette.surface2)
            if !data.isEmpty, let image = NSImage(data: data) {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "person").font(.system(size: size * 0.52)).foregroundStyle(Palette.text)
            }
        }
        .frame(width: size, height: size).clipShape(Circle()).accessibilityHidden(true)
    }
}

struct ProfileEditor: View {
    @AppStorage("profileDisplayName") private var savedName = UserProfile.fallback
    @AppStorage("profileCallMe") private var savedCall = ""
    @AppStorage("profilePhoto") private var savedPhoto = Data()
    @StateObject private var name = Box(UserProfile.displayName)
    @StateObject private var call = Box(UserDefaults.standard.string(forKey: "profileCallMe") ?? "")
    @StateObject private var photo = Box(UserDefaults.standard.data(forKey: "profilePhoto") ?? Data())
    @Environment(Accounts.self) private var accounts
    @StateObject private var issue = Box(false)

    private var valid: Bool {
        !name.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        [name.value, call.value].allSatisfy { $0.count <= 80 && $0.rangeOfCharacter(from: .controlCharacters) == nil }
    }
    private var changed: Bool { name.value != savedName || call.value != savedCall || photo.value != savedPhoto }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 16) {
                    ProfilePicture(size: 72, data: photo.value)
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Button(action: choosePhoto) {
                                Text("Upload photo…").font(Fonts.smallStrong)
                                    .padding(.horizontal, 10).frame(height: 28)
                                    .background(Palette.surface2, in: RoundedRectangle(cornerRadius: 7))
                                    .contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            GhostButton(label: "Use default") { photo.value = Data(); issue.value = false }
                                .disabled(photo.value.isEmpty)
                        }
                        Text(issue.value ? "Couldn’t load this image. Try another file." : "PNG, JPEG or HEIC · Stays on this Mac")
                            .font(Fonts.small).foregroundStyle(issue.value ? Palette.red : Palette.text2)
                    }
                }
                field("Display name", name)
                field("What should models call you?", call, placeholder: "No preference")
                HStack(spacing: 8) {
                    ForEach(accounts.connected, id: \.self) { Avatar(provider: $0, size: 24) }
                    Text(call.value.isEmpty ? "No preferred name" : "Preferred name · \(call.value)")
                        .lineLimit(1).font(Fonts.body).foregroundStyle(Palette.text)
                    Spacer()
                }
                .padding(15).background(Palette.surface, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.border))
                Text(valid ? "Your display name stays local. Models use your preferred name only when needed." : "Enter a display name. Use up to 80 characters per field.")
                    .font(Fonts.small).foregroundStyle(valid ? Palette.text2 : Palette.red)
                HStack {
                    Spacer()
                    GhostButton(label: "Cancel") { name.value = savedName; call.value = savedCall; photo.value = savedPhoto; issue.value = false }
                    PrimaryButton(label: "Save") {
                        name.value = name.value.trimmingCharacters(in: .whitespacesAndNewlines)
                        call.value = call.value.trimmingCharacters(in: .whitespacesAndNewlines)
                        savedName = name.value; savedCall = call.value; savedPhoto = photo.value
                    }
                    .disabled(!valid || !changed)
                }
            }.padding(.horizontal, 26).padding(.vertical, 18)
        }
    }
    private func field(_ label: String, _ value: Box<String>, placeholder: String = "") -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label).font(Fonts.panel).foregroundStyle(Palette.text)
            TextField(placeholder, text: Binding(get: { value.value }, set: { value.value = $0 }))
                .accessibilityLabel(label).textFieldStyle(.plain).font(Fonts.body).foregroundStyle(Palette.text)
                .padding(.horizontal, 12).frame(height: 40)
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.borderStrong))
        }
    }
    private func choosePhoto() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .heic]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let image = UserProfile.thumbnail(url) else { issue.value = true; return }
        photo.value = image
        issue.value = false
    }
}
