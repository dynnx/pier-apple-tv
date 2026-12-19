import Foundation
import Observation
import UIKit

/// Lets Harbor on a paired iPhone see and control what plays here. JSON over HTTP on the home network, under
/// `/remote/v1`, announced as `_harbor-link._tcp`. Runs while the app is in the foreground and the setting is on.
///
/// It shares the phone page's HTTP code and nothing else: its own port, its own tokens, and no call that returns keys,
/// addons or stream addresses in the open. A paired iPhone can press Harbor's buttons, so it can do here what the Siri Remote can.
/// It can also share its manga lists and have manga extensions installed, and keeps its choices the same as here (`RemoteSync`).
@Observable
@MainActor
final class RemoteServer {
    static let shared = RemoteServer()

    enum Phase: Equatable {
        case off, starting, listening
        case failed(String)
    }

    private(set) var phase: Phase = .off
    /// This Apple TV's name as iPhones see it.
    private(set) var deviceName = "Apple TV"

    var isRunning: Bool { listener != nil }

    @ObservationIgnored private var listener: PhoneLinkListener?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var foreground = false
    @ObservationIgnored private var restartTask: Task<Void, Never>?
    @ObservationIgnored private var installed = false
    /// Open long polls per device, oldest first.
    @ObservationIgnored private var polls: [String: [UUID]] = [:]

    private struct Pairing {
        var deviceID: String
        var deviceName: String
        var code: String
        var expires: Date
        var failures = 0
    }
    @ObservationIgnored private var pairing: Pairing?
    @ObservationIgnored private var pairingStarts: [Date] = []
    @ObservationIgnored private var pairingTask: Task<Void, Never>?

    private static let pairingLifetime: TimeInterval = 120
    private static let maxFailures = 5
    /// Codes shown per ten minutes. With five guesses each, a four digit code stays out of reach.
    private static let maxStarts = 6
    private static let maxPollsPerDevice = 3

    private init() {}

    /// Also who this Apple TV is to another Harbor it sends a title to.
    var identifier: String {
        let stored = AppSettings.shared[.remoteID]
        if !stored.isEmpty { return stored }
        let fresh = UUID().uuidString.lowercased()
        AppSettings.shared[.remoteID] = fresh
        return fresh
    }

    private var txtRecord: [String: String] { ["id": identifier, "name": deviceName, "api": "1"] }

    // MARK: Lifecycle

    func install() {
        guard !installed else { return }
        installed = true
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.foreground = true
                self?.refresh()
            }
        }
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.foreground = false
                self?.refresh()
            }
        }
    }

    /// Starts or stops to match the setting and whether the app is in front.
    func refresh() {
        let wanted = foreground && AppSettings.shared[.remoteEnabled]
        if wanted, listener == nil { start() }
        if !wanted, listener != nil || phase != .off { stop() }
    }

    private func start() {
        generation += 1
        let run = generation
        phase = .starting
        let created = PhoneLinkListener(
            txtRecord: txtRecord, maxConnections: 40,
            responder: { [weak self] request in
                await self?.respond(to: request, run: run) ?? .json(503, ["error": "off"])
            },
            onEvent: { [weak self] event in
                Task { @MainActor in self?.handle(event, run: run) }
            })
        listener = created
        // The same port each time, so an iPhone that remembers the address reconnects at once.
        created.start(preferredPort: UInt16(exactly: AppSettings.shared[.remotePort]).flatMap { $0 == 0 ? nil : $0 })
    }

    private func stop() {
        restartTask?.cancel()
        restartTask = nil
        listener?.stop()
        listener = nil
        generation += 1
        polls = [:]
        endPairing()
        phase = .off
    }

    private func handle(_ event: PhoneLinkListener.Event, run: Int) {
        guard run == generation, listener != nil else { return }
        switch event {
        case .ready(let port):
            phase = .listening
            if AppSettings.shared[.remotePort] != Int(port) { AppSettings.shared[.remotePort] = Int(port) }
        case .registered(let name):
            guard !name.isEmpty, name != deviceName else { return }
            deviceName = name
            listener?.updateTXTRecord(txtRecord)
        case .failed(let reason):
            stop()
            phase = .failed(reason)
            restartTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(8))
                guard !Task.isCancelled else { return }
                self?.refresh()
            }
        }
    }

    // MARK: Requests

    private static let prefix = "/remote/v1"

    private func respond(to request: PhoneLinkHTTPRequest, run: Int) async -> PhoneLinkHTTPResponse {
        guard run == generation else { return .json(503, ["error": "off"]) }
        // Browsers send Origin with anything a page can make them post; the iPhone app never does.
        guard request.header("origin") == nil else { return .json(403, ["error": "forbidden"]) }
        guard request.path.hasPrefix(Self.prefix + "/") else { return .json(404, ["error": "not-found"]) }
        let route = String(request.path.dropFirst(Self.prefix.count))

        if route == "/info" {
            guard request.method == .get else { return Self.wrongMethod }
            return .json(["app": "HarborTV", "api": 1, "id": identifier, "name": deviceName, "sync": 1])
        }
        var body: [String: Any] = [:]
        if request.method == .post {
            guard (request.header("content-type") ?? "").lowercased().hasPrefix("application/json") else {
                return .json(415, ["error": "send-json"])
            }
            guard let object = request.jsonObject else { return .json(400, ["error": "bad-json"]) }
            body = object
        }
        switch route {
        case "/pair/start": return request.method == .post ? startPairing(body) : Self.wrongMethod
        case "/pair/finish": return request.method == .post ? finishPairing(body) : Self.wrongMethod
        default: break
        }

        guard let device = authorized(request) else { return .json(401, ["error": "pair"]) }
        switch route {
        case "/state":
            guard request.method == .get else { return Self.wrongMethod }
            return await state(request, device: device, run: run)
        case "/command":
            guard request.method == .post else { return Self.wrongMethod }
            return await command(body)
        case "/open":
            guard request.method == .post else { return Self.wrongMethod }
            return await open(body)
        case "/sync":
            guard request.method == .post else { return Self.wrongMethod }
            return RemoteSync.shared.answer(request.body, from: device)
        case "/vault":
            return await RemoteSync.shared.vault(request, from: device)
        case "/manga/sync", "/manga/open", "/manga/extensions":
            guard request.method == .post else { return Self.wrongMethod }
            return await manga(String(route.dropFirst("/manga/".count)), body)
        default:
            return .json(404, ["error": "not-found"])
        }
    }

    private static let wrongMethod = PhoneLinkHTTPResponse.json(405, ["error": "method"])

    private func authorized(_ request: PhoneLinkHTTPRequest) -> RemoteDevice? {
        guard let header = request.header("authorization"), header.lowercased().hasPrefix("bearer ") else { return nil }
        return RemoteDevices.device(token: header.dropFirst(7).trimmingCharacters(in: .whitespaces))
    }

    static func text(_ value: Any?, max: Int) -> String? {
        guard let raw = value as? String else { return nil }
        let visible = String(String.UnicodeScalarView(raw.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }))
        let trimmed = visible.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : String(trimmed.prefix(max))
    }

    /// A finite number; JSON true and false also arrive as NSNumber and are refused.
    static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue.isFinite else { return nil }
        return number.doubleValue
    }

    // MARK: Pairing

    private func startPairing(_ body: [String: Any]) -> PhoneLinkHTTPResponse {
        guard let id = body["deviceId"] as? String, (8...100).contains(id.count) else { return .json(400, ["error": "deviceId"]) }
        let now = Date()
        pairingStarts.removeAll { now.timeIntervalSince($0) > 600 }
        // One iPhone at a time: another may not replace the code someone is typing.
        if let pairing, pairing.expires > now, pairing.deviceID != id { return .json(429, ["error": "busy"]) }
        if let last = pairingStarts.last, now.timeIntervalSince(last) < 2 { return .json(429, ["error": "slow-down"]) }
        guard pairingStarts.count < Self.maxStarts else { return .json(429, ["error": "slow-down"]) }
        pairingStarts.append(now)

        let name = Self.text(body["deviceName"], max: 40) ?? "iPhone"
        var code = PhoneLinkSecurity.randomPairingCode()
        #if DEBUG
        // Development aid: `HARBOR_PAIR_CODE=<four digits>` is the code every time, for tests with simulators.
        if let fixed = ProcessInfo.processInfo.environment["HARBOR_PAIR_CODE"] { code = fixed }
        #endif
        pairing = Pairing(deviceID: id, deviceName: name, code: code, expires: now.addingTimeInterval(Self.pairingLifetime))
        RemoteOverlay.shared.showPairing(code: code, device: name)
        pairingTask?.cancel()
        pairingTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.pairingLifetime))
            guard !Task.isCancelled else { return }
            self?.endPairing()
        }
        return .json(["expiresIn": Int(Self.pairingLifetime)])
    }

    private func finishPairing(_ body: [String: Any]) -> PhoneLinkHTTPResponse {
        guard let id = body["deviceId"] as? String, let code = body["code"] as? String else { return .json(400, ["error": "code"]) }
        guard var current = pairing, current.expires > Date(), current.deviceID == id else { return .json(403, ["error": "expired"]) }
        guard PhoneLinkSecurity.constantTimeEquals(code.trimmingCharacters(in: .whitespaces), current.code) else {
            current.failures += 1
            if current.failures >= Self.maxFailures {
                endPairing()
                return .json(403, ["error": "expired"])
            }
            pairing = current
            return .json(403, ["error": "wrong-code", "triesLeft": Self.maxFailures - current.failures])
        }
        endPairing()
        let key = body["key"] as? String
        let token = RemoteDevices.add(id: current.deviceID, name: current.deviceName, profile: RemoteSync.profileToPair,
                                      key: LinkVaultBox.publicKey(key) == nil ? nil : key)
        pairingStarts = []
        RemoteOverlay.shared.show(notice: "\(current.deviceName) can now control Pier")
        return .json(["token": token, "key": RemoteSync.identityText])
    }

    private func endPairing() {
        pairingTask?.cancel()
        pairingTask = nil
        guard pairing != nil else { return }
        pairing = nil
        RemoteOverlay.shared.hidePairing()
    }

    // MARK: State and commands

    private func state(_ request: PhoneLinkHTTPRequest, device: RemoteDevice, run: Int) async -> PhoneLinkHTTPResponse {
        let monitor = PlaybackMonitor.shared
        monitor.sample()
        let wait = min(25, max(0, request.query["wait"].flatMap(Double.init) ?? 0))
        guard let since = request.query["since"].flatMap(Int.init), since == monitor.revision, wait > 0 else {
            return .json(monitor.stateJSON())
        }
        // A phone that lost its connection polls again; its oldest request gives way instead of holding a socket.
        let poll = UUID()
        polls[device.id, default: []].append(poll)
        if let open = polls[device.id], open.count > Self.maxPollsPerDevice { polls[device.id] = Array(open.suffix(Self.maxPollsPerDevice)) }
        defer {
            polls[device.id]?.removeAll { $0 == poll }
            if polls[device.id]?.isEmpty == true { polls[device.id] = nil }
        }
        let deadline = Date().addingTimeInterval(wait)
        while Date() < deadline {
            try? await Task.sleep(for: .milliseconds(100))
            guard run == generation else { return .json(503, ["error": "off"]) }
            monitor.sample()
            if monitor.revision != since || polls[device.id]?.contains(poll) != true { break }
        }
        // Forgotten on the TV while waiting.
        guard authorized(request) != nil else { return .json(401, ["error": "pair"]) }
        return .json(monitor.stateJSON())
    }

    private func command(_ body: [String: Any]) async -> PhoneLinkHTTPResponse {
        guard let name = body["command"] as? String else { return .json(400, ["error": "command"]) }
        if let answer = await browse(name, body) { return answer }
        let monitor = PlaybackMonitor.shared
        switch monitor.perform(name, value: Self.number(body["value"]), id: body["id"] as? String) {
        case .nothingPlaying: return .json(409, ["error": "nothing-playing"])
        case .invalid(let message): return .json(400, ["error": "invalid", "message": message])
        case .done: break
        }
        // The engine answers a moment later; give it that moment so the reply shows the result.
        let before = monitor.revision
        for _ in 0..<5 {
            try? await Task.sleep(for: .milliseconds(60))
            monitor.sample()
            if monitor.revision != before { break }
        }
        return .json(monitor.stateJSON())
    }

    /// Buttons, pages and typing: what works with nothing playing. Nil for the player's own commands.
    private func browse(_ name: String, _ body: [String: Any]) async -> PhoneLinkHTTPResponse? {
        let id = body["id"] as? String
        func refuse(_ message: String) -> PhoneLinkHTTPResponse { .json(400, ["error": "invalid", "message": message]) }
        switch name {
        case "key", "hold", "release":
            guard let key = id.flatMap(RemoteKeys.Key.init(rawValue:)) else { return refuse("Unknown button.") }
            guard RemoteKeys.isAvailable else { return refuse("This Apple TV doesn't take button presses from an iPhone.") }
            switch name {
            case "hold": RemoteKeys.hold(key)
            case "release": RemoteKeys.release(key)
            default: RemoteKeys.press(key)
            }
        case "page":
            guard AppGates.isPastGates else { return Self.needsProfile }
            guard let room = id.flatMap(RoomID.init(rawValue:)), AppGates.visibleRooms.contains(room) else {
                return refuse("That page is hidden on the Apple TV.")
            }
            await RemoteBrowsing.open(room)
        case "text":
            guard let text = body["text"] as? String, text.count <= 4000 else { return refuse("There is nothing to type.") }
            guard RemoteTyping.enter(text) else { return refuse("No text field is open on the Apple TV.") }
        case "textDone": RemoteTyping.finish()
        case "cancel": RemoteOpener.shared.cancel()
        default: return nil
        }
        // Focus and the page follow a moment later.
        try? await Task.sleep(for: .milliseconds(60))
        return .json(PlaybackMonitor.shared.stateJSON())
    }

    private static let needsProfile = PhoneLinkHTTPResponse.json(409, ["error": "profile", "message": "Choose a profile on the Apple TV first."])

    private func open(_ body: [String: Any]) async -> PhoneLinkHTTPResponse {
        if body["type"] as? String == "channel" {
            guard AppGates.isPastGates else { return Self.needsProfile }
            guard let name = Self.text(body["name"], max: 200) else { return .json(400, ["error": "invalid", "message": "That channel has no name."]) }
            if let problem = RemoteOpener.shared.openChannel(name: name, guideID: Self.text(body["id"], max: 200)) {
                return .json(404, ["error": "channel", "message": problem])
            }
            return .json(202, ["accepted": true])
        }
        guard let id = Self.text(body["id"], max: 200), let rawType = body["type"] as? String,
              let type = MediaType(rawValue: rawType), [.movie, .series, .anime].contains(type) else {
            return .json(400, ["error": "invalid", "message": "Only films and shows can be opened."])
        }
        guard AppGates.isPastGates else { return Self.needsProfile }
        let title = Self.text(body["name"], max: 200) ?? "Loading…"
        // Fetched by the TV, so only an ordinary https picture from a known host.
        let poster = PlaybackMonitor.publicArtwork((body["poster"] as? String).flatMap(URL.init(string:)))
        if body["show"] as? Bool == true {
            // Its rating isn't known before the page has loaded.
            guard !ParentalGate.isActive else {
                return .json(403, ["error": "kids", "message": "The Apple TV is on a kids profile. Play the title instead."])
            }
            await RemoteBrowsing.show(MediaItem(id: id, type: type, title: title, poster: poster.flatMap(URL.init(string:))))
            return .json(202, ["accepted": true])
        }
        let position = Self.number(body["position"]).map { max(0, $0) }
        RemoteOpener.shared.open(type: type, id: id, title: title, poster: poster, videoID: Self.text(body["videoId"], max: 300), position: position)
        return .json(202, ["accepted": true])
    }

    private func manga(_ action: String, _ body: [String: Any]) async -> PhoneLinkHTTPResponse {
        guard AppGates.isPastGates else {
            return .json(409, ["error": "profile", "message": "Choose a profile on the Apple TV first."])
        }
        // Nobody can tell which of these titles suit a child.
        guard !ParentalGate.isActive else {
            return .json(403, ["error": "kids", "message": "The Apple TV is on a kids profile, which doesn't take manga from an iPhone."])
        }
        switch action {
        case "sync":
            guard let data = try? JSONSerialization.data(withJSONObject: body), let body = LinkValue(data: data) else { return .json(400, ["error": "invalid"]) }
            return PhoneLinkHTTPResponse(status: 200, contentType: "application/json; charset=utf-8", body: RemoteManga.sync(body).data)
        case "open":
            guard let item = RemoteManga.Item(body) else { return .json(400, ["error": "invalid", "message": "The Apple TV can't look that title up."]) }
            RemoteOpener.shared.open(item)
            return .json(202, ["accepted": true])
        default:
            let addresses = (body["urls"] as? [Any] ?? []).compactMap { Self.text($0, max: 1000) }
            let others = (body["addons"] as? [Any] ?? []).compactMap(RemoteManga.Sent.init)
            guard !addresses.isEmpty || !others.isEmpty else { return .json(400, ["error": "invalid", "message": "There is nothing to install."]) }
            return .json(await RemoteManga.install(Array(addresses.prefix(12)), Array(others.prefix(12))))
        }
    }
}
