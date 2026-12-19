import SwiftUI

/// A profile's avatar: its symbol (or emoji) on its color.
struct SettingsProfileAvatar: View {
    let profile: Profile
    var size: CGFloat = 96

    var body: some View {
        SettingsAvatarBadge(avatar: profile.avatar, color: profile.color, size: size)
            .overlay(alignment: .bottomTrailing) {
                if !profile.pin.isEmpty {
                    Image(systemName: "lock.fill").font(.system(size: size * 0.16, weight: Studio.on ? .semibold : .bold)).foregroundStyle(.white)
                        .padding(size * 0.07).background(.black.opacity(0.65), in: Circle())
                }
            }
    }
}

struct SettingsAvatarBadge: View {
    let avatar: String
    let color: Color
    var size: CGFloat = 96

    /// SF Symbol names are ASCII words joined by dots; anything else is drawn as text (an emoji).
    private var isSymbol: Bool {
        !avatar.isEmpty && avatar.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == ".") }
    }

    var body: some View {
        ZStack {
            if Studio.on {
                Circle().fill(color)
            } else {
                Circle().fill(LinearGradient(colors: [color, color.opacity(0.72)], startPoint: .top, endPoint: .bottom))
            }
            if isSymbol {
                Image(systemName: avatar).font(.system(size: size * 0.44, weight: .semibold)).foregroundStyle(.black.opacity(0.78))
            } else {
                Text(avatar.isEmpty ? "?" : avatar).font(.system(size: size * 0.5))
            }
        }
        .frame(width: size, height: size)
    }
}

/// Profiles: who uses this Apple TV. Each has its own settings, accounts, library and history.
struct SettingsProfilesSection: View {
    @Environment(\.theme) private var theme
    @Environment(\.navigate) private var navigate
    @State private var unlocking: Profile?
    @State private var toldAll = false

    var body: some View {
        let settings = AppSettings.shared
        SettingsStack {
            ForEach(settings.profiles) { profile in
                Button {
                    if profile.pin.isEmpty { navigate(SettingsProfileEditor.route(profile.id)) } else { unlocking = profile }
                } label: {
                    HStack(spacing: 22) {
                        SettingsProfileAvatar(profile: profile, size: 64)
                        ListRowLabel(title: profile.name, detail: facts(profile),
                                     value: profile.id == settings.activeProfileID ? "Watching now" : nil, showsChevron: true)
                    }
                }
                .buttonStyle(ListRowButtonStyle(selected: profile.id == settings.activeProfileID))
            }
            SettingsLinkRow(symbol: "plus.circle", title: "Add a profile",
                            detail: "A separate library, history, accounts and settings") { SettingsProfileEditor.route(nil) }
            SettingsHeading("Switch")
            SettingsActionRow(symbol: "person.2.circle", title: "Switch profile", detail: "Show the \"Who's watching?\" screen") {
                NotificationCenter.default.post(name: .harborShowProfilePicker, object: nil)
            }
            ToggleRow(symbol: "person.crop.circle.badge.questionmark", title: "Ask who's watching when Pier opens",
                      detail: "Only when there is more than one profile. One with a PIN always asks for it.",
                      isOn: Binding { settings[.askWhoAtLaunch] } set: { settings[.askWhoAtLaunch] = $0; toldAll = false })
            if CloudSync.shared.isSignedIn {
                SettingsActionRow(symbol: "rectangle.on.rectangle", title: "Use on all my devices",
                                  detail: toldAll ? "Done. Your other devices change the next time they sync."
                                      : settings[.askWhoAtLaunch] ? "Turns the question on for every device in your Pier account"
                                      : "Turns the question off on every device in your Pier account") {
                    CloudSync.shared.askEverywhere()
                    toldAll = true
                }
            }
            SettingsNote("A profile with a PIN asks for it when it is chosen and before it can be edited. Kid profiles see only what a kid should and cannot open Settings without a grown-up's PIN.")
        }
        .fullScreenCover(item: $unlocking) { profile in
            SettingsPinPad(title: profile.name, subtitle: "Enter this profile's PIN to edit it", expected: profile.pin,
                           onComplete: { _ in
                               unlocking = nil
                               navigate(SettingsProfileEditor.route(profile.id))
                           },
                           onCancel: { unlocking = nil })
                .settingsCoverChrome(theme)
        }
    }

    private func facts(_ profile: Profile) -> String? {
        var parts: [String] = []
        if profile.isKid { parts.append("Kid profile") }
        if !profile.pin.isEmpty { parts.append("PIN locked") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// Creates or edits a profile. `profileID == nil` makes a new one on Save.
struct SettingsProfileEditor: View {
    let profileID: String?
    /// Called after saving or deleting, with the saved profile's id (nil after a delete or cancel).
    var onDone: ((String?) -> Void)? = nil

    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var avatar = "person.fill"
    @State private var colorIndex = 0
    @State private var isKid = false
    @State private var pin = ""
    @State private var loaded = false
    @State private var choosingPIN = false
    @State private var confirmDelete = false

    static let avatars = ["person.fill", "face.smiling.inverse", "star.fill", "heart.fill", "bolt.fill", "moon.stars.fill",
                          "sun.max.fill", "leaf.fill", "flame.fill", "pawprint.fill", "gamecontroller.fill", "music.note",
                          "film.fill", "popcorn.fill", "sparkles", "teddybear.fill", "crown.fill", "globe.americas.fill"]

    static func route(_ id: String?) -> Route {
        Route(id: "settings-profile:\(id ?? "new")") { SettingsProfileEditor(profileID: id) }
    }

    private var existing: Profile? { profileID.flatMap { id in AppSettings.shared.profiles.first { $0.id == id } } }
    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        let settings = AppSettings.shared
        ScrollView {
            SettingsStack(spacing: 16) {
                HStack(spacing: 30) {
                    SettingsAvatarBadge(avatar: avatar, color: Profile.avatarColors[colorIndex % Profile.avatarColors.count], size: 132)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(existing == nil ? "New profile" : "Edit profile").font(.harborTitle).foregroundStyle(theme.ink)
                        Text(trimmedName.isEmpty ? "Give it a name" : trimmedName).font(Studio.on ? .studio(Studio.labelSize) : .harborBody).foregroundStyle(theme.inkMuted)
                    }
                }
                .padding(.bottom, 12)
                .settingsBlock()

                SettingsField(label: "Name", placeholder: "Name", text: $name, contentType: .name)

                SettingsHeading("Picture")
                ScrollView(.horizontal) {
                    HStack(spacing: 20) {
                        ForEach(Self.avatars, id: \.self) { symbol in
                            Button { avatar = symbol } label: {
                                Image(systemName: symbol).font(.system(size: 34, weight: Studio.on ? .medium : .semibold))
                                    .foregroundStyle(avatar == symbol ? (Studio.on ? theme.canvas : theme.onAccent) : theme.ink)
                                    .frame(width: 92, height: 92)
                                    .background(avatar == symbol ? (Studio.on ? theme.ink : theme.accent) : theme.raised)
                            }
                            .buttonStyle(CardButtonStyle(radius: 46))
                            .accessibilityAddTraits(avatar == symbol ? .isSelected : [])
                        }
                    }
                    .padding(.vertical, 18).padding(.horizontal, 12)
                }
                .scrollClipDisabled()
                .focusSection()
                .settingsBlock()

                SettingsHeading("Color")
                HStack(spacing: 20) {
                    ForEach(Profile.avatarColors.indices, id: \.self) { index in
                        Button { colorIndex = index } label: {
                            Profile.avatarColors[index]
                                .frame(width: 76, height: 76)
                                .overlay { if colorIndex == index { Image(systemName: "checkmark").font(.system(size: 30, weight: Studio.on ? .semibold : .bold)).foregroundStyle(.black.opacity(0.75)) } }
                        }
                        .buttonStyle(CardButtonStyle(radius: 38))
                    }
                }
                .padding(.vertical, 12).padding(.horizontal, 12)
                .focusSection()
                .settingsBlock()

                SettingsHeading("Access")
                ToggleRow(symbol: "figure.and.child.holdinghands", title: "Kid profile",
                          detail: "Only shows titles rated for children and keeps Settings behind a grown-up's PIN", isOn: $isKid)
                SettingsActionRow(symbol: pin.isEmpty ? "lock.open" : "lock.fill", title: pin.isEmpty ? "Set a PIN" : "Change the PIN",
                                  detail: "Four digits asked for when this profile is chosen", value: pin.isEmpty ? "No PIN" : "PIN set") {
                    choosingPIN = true
                }
                if !pin.isEmpty {
                    SettingsActionRow(symbol: "lock.slash", title: "Remove the PIN") { pin = "" }
                }

                HStack(spacing: 20) {
                    Button(existing == nil ? "Create profile" : "Save") { save() }
                        .buttonStyle(HarborButtonStyle(.primary))
                        .disabled(trimmedName.isEmpty)
                    if onDone != nil {
                        Button("Cancel") { onDone?(nil) }.buttonStyle(HarborButtonStyle(.secondary))
                    }
                    if existing != nil, settings.profiles.count > 1 {
                        Button("Delete profile") { confirmDelete = true }.buttonStyle(HarborButtonStyle(.destructive))
                    }
                }
                .padding(.top, 26)
                .focusSection()
                .settingsBlock()
            }
            .frame(maxWidth: 1240, alignment: .leading)
            .padding(.horizontal, Metrics.gutter)
            .padding(.top, 40)
            .padding(.bottom, 80)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear(perform: load)
        .fullScreenCover(isPresented: $choosingPIN) {
            SettingsPinSetup(onDone: { pin = $0; choosingPIN = false }, onCancel: { choosingPIN = false })
                .settingsCoverChrome(theme)
        }
        .alert("Delete \(existing?.name ?? "this profile")?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) {
                if let id = profileID { AppSettings.shared.deleteProfile(id: id) }
                finish(nil)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Its settings, sign-ins and history on this Apple TV are removed." + (CloudSync.shared.isSignedIn && existing?.id != TVCloudHome.shared.firstID ? " The profile goes on your other devices too." : "")
                 + " Accounts on Stremio, Trakt and other services are not touched.")
        }
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        if let existing {
            name = existing.name; avatar = existing.avatar; colorIndex = existing.colorIndex
            isKid = existing.isKid; pin = existing.pin
        } else {
            colorIndex = AppSettings.shared.profiles.count % Profile.avatarColors.count
        }
    }

    private func save() {
        let settings = AppSettings.shared
        var profile = existing ?? settings.addProfile(name: trimmedName, isKid: isKid, avatar: avatar)
        profile.name = trimmedName
        profile.avatar = avatar
        profile.colorIndex = colorIndex
        profile.isKid = isKid
        profile.pin = pin
        settings.updateProfile(profile)
        finish(profile.id)
    }

    private func finish(_ id: String?) {
        if let onDone { onDone(id) } else { dismiss() }
    }
}
