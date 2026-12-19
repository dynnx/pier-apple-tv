import SwiftUI

/// Watch Together: pick a relay, start or join a room, see who is there, chat and leave.
/// Pushed with `navigate(TogetherRoutes.home())`. Everything is reachable with the remote; text is
/// typed on the system keyboard.
struct TogetherHomeView: View {
    @State private var store = TogetherStore.shared
    @State private var code = ""
    @State private var nameDraft = ""
    @State private var relayDraft = ""
    @State private var chatDraft = ""
    @State private var editingRelay = false
    @State private var relayOutcome: SettingsCheckOutcome?
    @State private var testingRelay = false
    @State private var codeProblem: String?
    @State private var confirmLeave = false
    @State private var loaded = false
    @Environment(\.theme) private var theme
    @Environment(\.navigate) private var navigate

    var body: some View {
        ScrollView {
            HStack(alignment: .top, spacing: 70) {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    if let link = store.pendingLink { pendingCard(link) }
                    if store.isInRoom {
                        roomSection
                    } else if store.hasRelay && !editingRelay {
                        lobbySection
                    } else {
                        relaySection
                    }
                }
                .frame(maxWidth: 1000, alignment: .leading)
                .focusSection()

                side
                    .frame(width: 520, alignment: .leading)
            }
            .padding(.horizontal, Metrics.gutter)
            .padding(.top, 40)
            .padding(.bottom, 80)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .confirmsStep(store.isHost && store.participants.count > 1 ? "You are the host. Leaving hands the room to someone else."
                                                               : "Leave this room?",
                  yes: "Leave room", no: "Stay", isPresented: $confirmLeave) { store.leave() }
        .onAppear {
            store.chatAppeared()
            guard !loaded else { return }
            loaded = true
            nameDraft = store.nickname
            relayDraft = store.relayURL
        }
        .onDisappear { store.chatDisappeared() }
        .animation(Studio.on ? .studio(0.26) : .easeOut(duration: 0.25), value: store.isInRoom)
        .animation(Studio.on ? .studio(0.26) : .easeOut(duration: 0.25), value: store.connection)
    }

    /// Studio has one white button at a time: an invitation's "Join" comes before everything else.
    private func lead(_ free: Bool = true) -> HarborButtonStyle.Kind {
        !Studio.on || (free && store.pendingLink == nil) ? .primary : .secondary
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Watch Together").font(.harborTitle).foregroundStyle(theme.ink)
            Text("Everyone plays the title on their own device and Pier keeps the picture in step. Play, pause and seek are shared with the room.")
                .font(.harborBody).foregroundStyle(theme.inkMuted).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, 14)
    }

    // MARK: Relay

    private var relaySection: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsHeading("Relay")
            Text("Rooms run on a small relay. Use the public one, or the relay you deployed from Pier on your computer (Settings, Relay).")
                .font(.harborCaption).foregroundStyle(theme.inkMuted).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 6)
            Button {
                relayDraft = TogetherWire.publicRelay
                saveRelay()
            } label: {
                Label("Use the public relay", systemImage: "globe")
            }
            .buttonStyle(HarborButtonStyle(lead()))
            .disabled(testingRelay)
            .padding(.vertical, 8)

            SettingsField(label: "Your own relay", placeholder: "wss://your-relay.workers.dev", text: $relayDraft, keyboard: .URL)
            HStack(spacing: 20) {
                Button(testingRelay ? "Checking…" : "Save and test") { saveRelay() }
                    .buttonStyle(HarborButtonStyle(.secondary))
                    .disabled(testingRelay || relayDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if store.hasRelay {
                    Button("Cancel") {
                        editingRelay = false
                        relayOutcome = nil
                    }
                    .buttonStyle(HarborButtonStyle(.ghost))
                }
            }
            if let relayOutcome { SettingsOutcomeLine(outcome: relayOutcome) }
        }
    }

    private func saveRelay() {
        switch store.interpret(relayDraft) {
        case .invite(let link):
            relayDraft = link.relayURL
            store.pendingLink = link
            editingRelay = false
        case .relay(let url):
            testingRelay = true
            relayOutcome = nil
            Task {
                let result = await TogetherClient.health(relay: url)
                testingRelay = false
                guard result.ok else {
                    relayOutcome = .failed(result.message)
                    return
                }
                store.relayURL = url
                relayDraft = url
                relayOutcome = nil
                editingRelay = false
            }
        default:
            relayOutcome = .failed("Type a relay address (wss://…) or an invite link.")
        }
    }

    private func pendingCard(_ link: TogetherInviteLink) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            cardLabel("You were invited", symbol: "envelope.open.fill")
            Text("Join room \(link.room)?").font(.harborRowTitle).foregroundStyle(theme.ink)
            Text("It runs on the relay at \(TogetherRelayURL.host(link.relayURL)). Joining saves that relay as yours. Only join rooms from people you know.")
                .font(.harborCaption).foregroundStyle(theme.inkMuted).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 20) {
                Button("Join") { store.join(link: link) }.buttonStyle(HarborButtonStyle(.primary))
                Button("Not now") { store.pendingLink = nil }.buttonStyle(HarborButtonStyle(.secondary))
            }
        }
        .padding(28)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.addonPanelFill, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    /// What a card is about: with a coloured symbol in the classic look, quiet words in Studio.
    @ViewBuilder
    private func cardLabel(_ text: String, symbol: String) -> some View {
        if Studio.on {
            Text(text).font(.studio(Studio.metaSize, .medium)).foregroundStyle(theme.inkMuted)
        } else {
            Label(text, systemImage: symbol).font(.harborCaption).foregroundStyle(theme.accent)
        }
    }

    // MARK: Not in a room

    private var codeReady: Bool { TogetherWire.normalizeRoomCode(code).count == TogetherWire.roomLength }

    private var lobbySection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 20) {
                Button {
                    commitName()
                    store.createRoom()
                } label: {
                    Label("Start a room", systemImage: "plus")
                }
                .buttonStyle(HarborButtonStyle(lead(!codeReady)))
                if let rejoin = store.rejoinCode {
                    Button {
                        commitName()
                        store.join(code: rejoin)
                    } label: {
                        Label("Rejoin \(rejoin)", systemImage: "arrow.uturn.backward")
                    }
                    .buttonStyle(HarborButtonStyle(.secondary))
                }
            }
            .padding(.vertical, 8)

            SettingsHeading("Join with a code")
            HStack(alignment: .bottom, spacing: 20) {
                TextField("ABC123", text: $code)
                    .keyboardType(.asciiCapable)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .onChange(of: code) { _, value in codeChanged(value) }
                    .onSubmit { joinCode() }
                    .frame(maxWidth: 520)
                Button("Join") { joinCode() }
                    .buttonStyle(HarborButtonStyle(codeReady ? lead() : .secondary))
                    .disabled(!codeReady)
            }
            if let codeProblem {
                SettingsOutcomeLine(outcome: .failed(codeProblem))
            } else {
                SettingsNote("Six letters and digits, shown on the screen of whoever started the room.")
            }

            SettingsHeading("How you appear")
            profileEditor

            SettingsHeading("Relay")
            Button {
                relayDraft = store.relayURL
                relayOutcome = nil
                editingRelay = true
            } label: {
                ListRowLabel(symbol: "antenna.radiowaves.left.and.right", title: "Relay",
                             detail: TogetherRelayURL.isPublic(store.relayURL) ? "The public relay" : nil,
                             value: TogetherRelayURL.host(store.relayURL), showsChevron: true)
            }
            .buttonStyle(ListRowButtonStyle())
        }
    }

    private func codeChanged(_ value: String) {
        codeProblem = nil
        // A typed invite link carries its own relay; ask before switching to it.
        if value.count > 8, case .invite(let link) = store.interpret(value) {
            code = ""
            store.pendingLink = link
            return
        }
        let clean = TogetherWire.normalizeRoomCode(value)
        if clean != value { code = clean }
    }

    private func joinCode() {
        commitName()
        if store.join(code: code) {
            code = ""
            codeProblem = nil
        } else {
            codeProblem = "A room code has six letters and digits."
        }
    }

    private var profileEditor: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 20) {
                TogetherAvatar(name: nameDraft.isEmpty ? store.nickname : nameDraft,
                               color: TogetherStore.color(hex: store.colorHex, name: store.nickname), size: 66)
                TextField("Your name", text: $nameDraft)
                    .textContentType(.name)
                    .autocorrectionDisabled()
                    .onSubmit { commitName() }
                    .frame(maxWidth: 620)
            }
            HStack(spacing: 18) {
                ForEach(TogetherStore.colors, id: \.self) { hex in
                    Button { store.colorHex = hex } label: {
                        Circle().fill(TogetherStore.color(hex: hex, name: ""))
                            .frame(width: 46, height: 46)
                            .overlay {
                                if hex == store.colorHex {
                                    Image(systemName: "checkmark").font(.system(size: 20, weight: Studio.on ? .semibold : .bold)).foregroundStyle(.black)
                                }
                            }
                    }
                    .buttonStyle(TogetherSwatchStyle())
                    .accessibilityLabel("Colour \(hex)")
                }
            }
            .padding(.leading, 6)
        }
    }

    /// The name is sent to the room when the keyboard closes, not on every letter.
    private func commitName() {
        let trimmed = String(nameDraft.trimmingCharacters(in: .whitespacesAndNewlines).prefix(32))
        guard !trimmed.isEmpty else {
            nameDraft = store.nickname
            return
        }
        if trimmed != store.nickname { store.nickname = trimmed }
    }

    // MARK: In a room

    private var roomSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 16) {
                    if Studio.on {
                        Text("Room code").font(.studio(Studio.metaSize, .medium)).foregroundStyle(theme.inkMuted)
                    } else {
                        Text("ROOM CODE").font(.harborTiny).tracking(2).foregroundStyle(theme.inkSubtle)
                    }
                    statusBadge
                }
                Text(store.room ?? "")
                    .font(Studio.on ? .studio(96, .semibold) : .system(size: 120, weight: .bold, design: .monospaced))
                    .tracking(Studio.on ? 6 : 14)
                    .foregroundStyle(theme.ink)
                    .lineLimit(1).minimumScaleFactor(0.5)
                    .accessibilityLabel("Room code \((store.room ?? "").map(String.init).joined(separator: " "))")
            }
            if store.connection == .error {
                SettingsOutcomeLine(outcome: .failed(store.snapshot.lastError ?? "Could not connect to the relay."))
            }
            if store.relayOutdated {
                SettingsNote("This relay is out of date. Redeploy it from Pier on your computer to keep playback in step.")
            }
            HStack(spacing: 20) {
                if store.connection == .error {
                    Button("Try again") { store.retry() }.buttonStyle(HarborButtonStyle(lead()))
                }
                Button { confirmLeave = true } label: {
                    Label("Leave room", systemImage: "rectangle.portrait.and.arrow.right")
                }
                .buttonStyle(HarborButtonStyle(.destructive))
            }
            .padding(.vertical, 8)

            if let invite = store.incomingInvite { inviteCard(invite) }
            if let summon = store.incomingSummon { summonCard(summon) }
            watchingCard

            SettingsHeading(store.participants.isEmpty ? "People" : TogetherFormat.people(store.participants.count))
            if store.participants.isEmpty {
                SettingsNote(store.connection == .connecting ? "Joining…" : "Nobody here yet.")
            }
            if Studio.on {
                if !store.participants.isEmpty { StudioGroup { people } }
            } else {
                people
            }
            if store.participants.count == 1, store.isJoined {
                SettingsNote("Share the code so others can join. They can type it in Pier on a TV, a phone or a computer.")
            }

            SettingsHeading("Your name")
            TextField("Your name", text: $nameDraft)
                .textContentType(.name)
                .autocorrectionDisabled()
                .onSubmit { commitName() }
                .frame(maxWidth: 620)

            SettingsHeading("Chat")
            chatList
            TextField("Say something", text: $chatDraft)
                .onSubmit { sendChat() }
            Button("Send") { sendChat() }
                .buttonStyle(HarborButtonStyle(.secondary, compact: true))
                .disabled(chatDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private var people: some View {
        ForEach(store.participants) { person in
            // A button so the list can be walked with the remote; it has nothing to do.
            Button {} label: {
                HStack(spacing: 20) {
                    TogetherAvatar(name: person.name, color: store.color(of: person), size: 52)
                        .opacity(person.away ? 0.45 : 1)
                    ListRowLabel(title: person.name, detail: status(of: person), value: role(of: person))
                }
            }
            .buttonStyle(ListRowButtonStyle())
        }
    }

    private var statusBadge: some View {
        HStack(spacing: 10) {
            switch store.connection {
            case .joined:
                Circle().fill(Studio.on ? theme.ink : Color(red: 0.42, green: 0.80, blue: 0.50)).frame(width: 12, height: 12)
                Text("Connected")
            case .connecting:
                ProgressView().scaleEffect(0.6)
                Text("Connecting")
            case .error, .disconnected:
                Circle().fill(theme.danger).frame(width: 12, height: 12)
                Text("Offline")
            }
        }
        .font(.harborTiny).foregroundStyle(theme.inkMuted)
    }

    private func role(of person: TogetherParticipant) -> String? {
        let parts = [person.id == store.snapshot.hostClientId ? "Host" : nil, person.id == store.clientId ? "You" : nil]
            .compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func status(of person: TogetherParticipant) -> String? {
        if person.away { return "Lost connection" }
        if store.snapshot.participantStatus[person.id] == "buffering" { return "Loading" }
        if let offset = store.snapshot.participantOffset[person.id], abs(offset) >= 1 {
            let seconds = max(1, Int(abs(offset).rounded()))
            return offset < 0 ? "\(seconds) s behind" : "\(seconds) s ahead"
        }
        return person.ready && store.snapshot.syncState?.mediaId != nil ? "Ready" : nil
    }

    /// What the room is watching, with a way in for someone who is not watching it yet.
    @ViewBuilder
    private var watchingCard: some View {
        if let state = store.sharedState {
            HStack(alignment: .center, spacing: 26) {
                RemoteImage(url: state.posterUrl.flatMap(URL.init(string:)), maxPixel: 400) { theme.raised }
                    .frame(width: 110, height: 165)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 8) {
                    AddonEyebrow(text: state.playing ? "Now watching" : "Paused on", tracking: 2)
                    Text(state.mediaTitle ?? "A title").font(.harborRowTitle).foregroundStyle(theme.ink).lineLimit(2)
                    if let episode = state.episode {
                        Text(TogetherFormat.episode(episode)).font(.harborCaption).foregroundStyle(theme.inkMuted).lineLimit(1)
                    }
                    if let notice = store.syncNotice, store.isSyncingPlayer {
                        Text(notice.text).font(.harborCaption).foregroundStyle(theme.inkMuted)
                    }
                    if !store.isSyncingPlayer, let invite = store.inviteForSharedTitle() {
                        HStack(spacing: 20) {
                            Button("Join in") { navigate(store.accept(invite)) }
                                .buttonStyle(HarborButtonStyle(lead(store.incomingInvite == nil && store.connection != .error), compact: true))
                            Button("Open title") { navigate(store.detailRoute(for: invite.invite)) }
                                .buttonStyle(HarborButtonStyle(.secondary, compact: true))
                        }
                        .padding(.top, 6)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.addonPanelFill, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        } else if store.isJoined {
            SettingsNote("Nothing is playing yet. Whoever starts a film or an episode invites the room to it.")
        }
    }

    private func inviteCard(_ incoming: TogetherIncomingInvite) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            cardLabel("\(incoming.name) is starting", symbol: "play.circle.fill")
            Text(incoming.invite.mediaTitle).font(.harborRowTitle).foregroundStyle(theme.ink).lineLimit(2)
            if let episode = incoming.invite.episode {
                Text(TogetherFormat.episode(episode)).font(.harborCaption).foregroundStyle(theme.inkMuted).lineLimit(1)
            }
            HStack(spacing: 20) {
                Button("Join in") { navigate(store.accept(incoming)) }.buttonStyle(HarborButtonStyle(lead(store.connection != .error), compact: true))
                Button("Open title") { navigate(store.detailRoute(for: incoming.invite)) }
                    .buttonStyle(HarborButtonStyle(.secondary, compact: true))
                Button("Not now") { store.incomingInvite = nil }.buttonStyle(HarborButtonStyle(.ghost, compact: true))
            }
            .padding(.top, 6)
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Studio.on ? theme.elevated : theme.accentSoft, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private func summonCard(_ incoming: TogetherIncomingSummon) -> some View {
        let title = incoming.target.mediaTitle ?? incoming.target.label ?? "something"
        return VStack(alignment: .leading, spacing: 12) {
            cardLabel("\(incoming.name) wants you to look at", symbol: "hand.point.right.fill")
            Text(title).font(.harborRowTitle).foregroundStyle(theme.ink).lineLimit(2)
            HStack(spacing: 20) {
                if incoming.target.mediaId != nil, incoming.target.mediaType != nil, incoming.target.view == nil {
                    Button("Open") {
                        if let route = store.accept(incoming) { navigate(route) }
                    }
                    .buttonStyle(HarborButtonStyle(Studio.on ? .secondary : .primary, compact: true))
                }
                Button("Dismiss") { store.incomingSummon = nil }.buttonStyle(HarborButtonStyle(.ghost, compact: true))
            }
            .padding(.top, 6)
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Studio.on ? theme.elevated : theme.accentSoft, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    @ViewBuilder
    private var chatList: some View {
        let recent = store.chat.suffix(8)
        if recent.isEmpty {
            SettingsNote("No messages yet.")
        } else {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(recent) { message in
                    if message.isSystem {
                        Text(message.text).font(.harborCaption).foregroundStyle(theme.addonHintInk)
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text(message.name).fontWeight(Studio.on ? .semibold : .bold)
                                .foregroundStyle(store.color(ofSender: message.from, name: message.name))
                            Text(message.text).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
                        }
                        .font(.harborLabel)
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.surface.opacity(Studio.on ? 1 : 0.45), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    private func sendChat() {
        let text = chatDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        store.sendChat(text)
        chatDraft = ""
    }

    // MARK: Side column

    /// The join link as a QR code while in a room; how it works otherwise.
    @ViewBuilder
    private var side: some View {
        if store.isInRoom, let link = store.inviteLink {
            VStack(alignment: .leading, spacing: 20) {
                QRCodeView(string: link.webURL, size: 300)
                Text("Scan to join from a phone or a computer").font(.harborLabel).foregroundStyle(theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Or type the code \(link.room) in Pier, under Watch Together. The room runs on \(TogetherRelayURL.host(link.relayURL)).")
                    .font(.harborCaption).foregroundStyle(theme.inkMuted).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 10)
        } else {
            VStack(alignment: .leading, spacing: 22) {
                ForEach(Array(Self.steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .firstTextBaseline, spacing: 14) {
                        Text("\(index + 1)").font(.harborCaption).foregroundStyle(theme.addonGoodInk).frame(width: 26, alignment: .leading)
                        Text(step).font(.harborCaption).foregroundStyle(theme.inkMuted).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.top, 150)
        }
    }

    private static let steps = [
        "Start a room, or join one with the six-character code a friend gives you.",
        "Play a film or an episode. Everyone in the room is invited to it and picks their own stream.",
        "Play, pause and seek on any device moves the whole room.",
    ]
}

// MARK: - Shared pieces

/// Initial on a coloured disc, as in the desktop room list.
struct TogetherAvatar: View {
    var name: String
    var color: Color
    var size: CGFloat = 52

    var body: some View {
        Text(String(name.trimmingCharacters(in: .whitespaces).prefix(1)).uppercased())
            .font(.system(size: size * 0.44, weight: Studio.on ? .semibold : .bold, design: Studio.on ? .default : .rounded))
            .foregroundStyle(.black)
            .frame(width: size, height: size)
            .background(color, in: Circle())
            .accessibilityHidden(true)
    }
}

/// A colour swatch: grows and gets a ring when focused.
private struct TogetherSwatchStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { SwatchBody(configuration: configuration) }

    private struct SwatchBody: View {
        let configuration: ButtonStyle.Configuration
        @Environment(\.isFocused) private var focused
        @Environment(\.theme) private var theme

        var body: some View {
            if Studio.on {
                configuration.label.studioFocus(focused, pressed: configuration.isPressed, radius: 23, scale: 1.1).padding(6)
            } else {
                configuration.label
                    .padding(6)
                    .overlay(Circle().strokeBorder(focused ? theme.ink : .clear, lineWidth: 4))
                    .scaleEffect(focused ? 1.18 : 1)
                    .animation(.spring(response: 0.25, dampingFraction: 0.8), value: focused)
            }
        }
    }
}
