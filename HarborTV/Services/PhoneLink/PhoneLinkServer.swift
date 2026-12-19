import Foundation
import Observation
#if canImport(UIKit)
import UIKit
#endif

/// Turns a phone on the same network into Harbor's keyboard: a tiny web server on this Apple TV that serves one page
/// (`PhoneLinkPage`) and accepts what it posts. Screens call `retain()` while they show the QR code and `release()` after.
@Observable
@MainActor
final class PhoneLinkServer {
    static let shared = PhoneLinkServer()

    enum Phase: Equatable {
        case stopped, starting, listening
        case failed(String)
    }

    private(set) var phase: Phase = .stopped
    /// `http://<ip>:<port>/?t=<token>` — what the QR code encodes. Nil until the server is listening.
    private(set) var url: String?
    /// Four digits the phone has to echo once before it may send anything.
    private(set) var pairingCode = PhoneLinkSecurity.randomPairingCode()
    /// True while a paired phone has the page open (it checks in every couple of seconds).
    private(set) var phoneConnected = false
    /// The outcome of the last thing the phone asked for.
    private(set) var lastResult: PhoneLinkResult?
    /// The text field currently waiting for the phone, if any.
    private(set) var pendingText: PhoneLinkTextRequest?

    var isRunning: Bool { phase == .listening }

    /// One line for the panel under the QR code.
    var statusText: String {
        switch phase {
        case .stopped: return "Phone link is off"
        case .starting: return "Starting…"
        case .failed(let reason): return reason
        case .listening:
            if let lastResult, phoneConnected { return lastResult.message }
            return phoneConnected ? "Phone connected" : "Waiting for your phone…"
        }
    }

    // MARK: Private state

    @ObservationIgnored private var listener: PhoneLinkListener?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var users = 0
    @ObservationIgnored private var token = ""
    @ObservationIgnored private var sessions: [String] = []
    @ObservationIgnored private var failedPairings = 0
    @ObservationIgnored private var pairingLockedUntil = Date.distantPast
    @ObservationIgnored private var lastSeen = Date.distantPast
    @ObservationIgnored private var lastPort: UInt16?
    @ObservationIgnored private var textWaiter: CheckedContinuation<String?, Never>?
    @ObservationIgnored private var lingerTask: Task<Void, Never>?
    @ObservationIgnored private var heartbeatTask: Task<Void, Never>?
    @ObservationIgnored private var suspended = false

    private static let maxSessions = 6
    private static let maxFailedPairings = 5
    private static let pairingLockout: TimeInterval = 30
    /// How long the server stays up after the last screen let go, so a paired phone survives moving between screens.
    private static let linger: Duration = .seconds(45)
    private static let presenceWindow: TimeInterval = 6

    private init() {
        #if canImport(UIKit)
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.appDidEnterBackground() }
        }
        center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.appWillEnterForeground() }
        }
        #endif
    }

    // MARK: Lifecycle

    /// A screen needs the server (it is showing the QR code or waiting for text). Balanced by `release()`.
    func retain() {
        users += 1
        lingerTask?.cancel()
        lingerTask = nil
        if listener == nil, !suspended { start() }
    }

    func release() {
        users = max(0, users - 1)
        guard users == 0, listener != nil else { return }
        // Nobody paired: nothing to keep alive. Otherwise give the viewer a moment to reach the next screen.
        guard !sessions.isEmpty else { stop(); return }
        lingerTask?.cancel()
        lingerTask = Task { [weak self] in
            try? await Task.sleep(for: Self.linger)
            guard !Task.isCancelled, let self, self.users == 0 else { return }
            self.stop()
        }
    }

    /// Forgets every paired phone and issues a new link and pairing code.
    func resetSession() {
        let wasRunning = listener != nil
        stop()
        lastPort = nil
        if wasRunning || users > 0 { start() }
    }

    private func start() {
        guard listener == nil else { return }
        generation += 1
        let run = generation
        token = PhoneLinkSecurity.randomToken()
        pairingCode = PhoneLinkSecurity.randomPairingCode()
        sessions = []
        failedPairings = 0
        pairingLockedUntil = .distantPast
        lastSeen = .distantPast
        phoneConnected = false
        lastResult = nil
        url = nil
        phase = .starting

        let created = PhoneLinkListener(
            // The iPhone remote's listener advertises while it runs; a second entry would only confuse the iPhone.
            advertises: !RemoteServer.shared.isRunning,
            responder: { [weak self] request in
                await self?.respond(to: request, run: run) ?? .text(503, "Pier is not listening.")
            },
            onEvent: { [weak self] event in
                Task { @MainActor in self?.handle(event, run: run) }
            })
        listener = created
        created.start(preferredPort: lastPort)

        heartbeatTask?.cancel()
        heartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self, !Task.isCancelled else { return }
                let present = Date().timeIntervalSince(self.lastSeen) < Self.presenceWindow
                if present != self.phoneConnected { self.phoneConnected = present }
            }
        }
    }

    private func stop() {
        lingerTask?.cancel()
        lingerTask = nil
        heartbeatTask?.cancel()
        heartbeatTask = nil
        listener?.stop()
        listener = nil
        generation += 1
        token = ""
        sessions = []
        url = nil
        phoneConnected = false
        phase = .stopped
    }

    private func handle(_ event: PhoneLinkListener.Event, run: Int) {
        guard run == generation, listener != nil else { return }
        switch event {
        case .ready(let port):
            lastPort = port
            guard let address = PhoneLinkLAN.ipv4Address() else {
                url = nil
                phase = .failed("This Apple TV is not connected to a network.")
                return
            }
            url = "http://\(address):\(port)/?t=\(token)"
            phase = .listening
        case .registered:
            break
        case .failed(let reason):
            url = nil
            phase = .failed(reason)
        }
    }

    private func appDidEnterBackground() {
        suspended = true
        finishText(nil)
        if listener != nil { stop() }
    }

    private func appWillEnterForeground() {
        suspended = false
        if users > 0, listener == nil { start() }
    }

    // MARK: Text channel

    /// Asks the phone for a line of text. Returns when the phone sends it, or nil when the request is cancelled
    /// (`cancelTextRequest()`, task cancellation, the app going to the background, or a newer request replacing it).
    func requestText(prompt: String, isSecure: Bool = false) async -> String? {
        finishText(nil)
        let request = PhoneLinkTextRequest(id: PhoneLinkSecurity.randomToken(), prompt: prompt, isSecure: isSecure)
        retain()
        defer { release() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
                if Task.isCancelled {
                    continuation.resume(returning: nil)
                } else {
                    pendingText = request
                    textWaiter = continuation
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, self.pendingText?.id == request.id else { return }
                self.finishText(nil)
            }
        }
    }

    func cancelTextRequest() { finishText(nil) }

    private func finishText(_ text: String?) {
        let waiter = textWaiter
        textWaiter = nil
        pendingText = nil
        waiter?.resume(returning: text)
    }

    // MARK: Requests

    private func respond(to request: PhoneLinkHTTPRequest, run: Int) async -> PhoneLinkHTTPResponse {
        guard run == generation, !token.isEmpty else { return .text(503, "Pier is not listening.") }

        // Nothing is served without the session token, not even a 404: an outsider learns nothing about the routes.
        let offered = request.header("x-harbor-token") ?? request.query["t"] ?? ""
        guard PhoneLinkSecurity.constantTimeEquals(offered, token) else {
            return .text(403, "Scan the QR code on your TV to open this page.")
        }

        switch (request.method, request.path) {
        case (.get, "/"):
            return .html(PhoneLinkPage.html())
        case (.post, "/api/pair"):
            return pair(request)
        case (.get, "/api/state"):
            guard authorized(request) else { return Self.needsPairing }
            return .json(stateJSON())
        case (.post, "/api/backup"):
            guard authorized(request) else { return Self.needsPairing }
            guard BackupDesk.shared.isOpen else { return .json(409, PhoneLinkResult.failure("Open Backup in Pier's settings on your TV first.").json) }
            guard let data = try? HarborBackup.current(code: BackupDesk.shared.code).encoded() else {
                return .json(500, PhoneLinkResult.failure("The backup could not be made.").json)
            }
            lastResult = .success("Backup sent to your phone")
            return PhoneLinkHTTPResponse(status: 200, contentType: "application/json; charset=utf-8", body: data)
        case (.post, "/api/restore"):
            guard authorized(request) else { return Self.needsPairing }
            let result = restore(request.body)
            lastResult = result
            return .json(result.json)
        case (.post, "/api/install"), (.post, "/api/manga"), (.post, "/api/text"), (.post, "/api/key"), (.post, "/api/playlist"):
            guard authorized(request) else { return Self.needsPairing }
            guard (request.header("content-type") ?? "").lowercased().hasPrefix("application/json") else {
                return .json(415, PhoneLinkResult.failure("Send JSON.").json)
            }
            guard let body = request.jsonObject else {
                return .json(400, PhoneLinkResult.failure("That request could not be read.").json)
            }
            let result = await perform(request.path, body)
            // The server may have been stopped or reset while a handler was running.
            guard run == generation else { return .text(503, "Pier is not listening.") }
            lastResult = result
            return .json(result.json)
        case (_, "/"), (_, "/api/pair"), (_, "/api/state"), (_, "/api/install"), (_, "/api/manga"), (_, "/api/text"), (_, "/api/key"), (_, "/api/playlist"),
             (_, "/api/backup"), (_, "/api/restore"):
            var response = PhoneLinkHTTPResponse.text(405, "Method not allowed.")
            response.extraHeaders = [("Allow", request.path == "/" || request.path == "/api/state" ? "GET" : "POST")]
            return response
        default:
            return .text(404, "Not found.")
        }
    }

    private static let needsPairing = PhoneLinkHTTPResponse.json(401, ["ok": false, "pairing": true, "message": "Enter the code shown on your TV."])

    private func authorized(_ request: PhoneLinkHTTPRequest) -> Bool {
        guard let offered = request.header("x-harbor-session"), !offered.isEmpty else { return false }
        var match = false
        for session in sessions where PhoneLinkSecurity.constantTimeEquals(offered, session) { match = true }
        if match {
            lastSeen = Date()
            if !phoneConnected { phoneConnected = true }
        }
        return match
    }

    private func pair(_ request: PhoneLinkHTTPRequest) -> PhoneLinkHTTPResponse {
        if Date() < pairingLockedUntil {
            return .json(429, ["ok": false, "message": "Too many wrong codes. Wait a moment, then use the new code on your TV."])
        }
        let offered = (request.jsonObject?["code"] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
        guard PhoneLinkSecurity.constantTimeEquals(offered, pairingCode) else {
            failedPairings += 1
            if failedPairings >= Self.maxFailedPairings {
                // Guessing gets five tries per code and then has to start over against a fresh one.
                failedPairings = 0
                pairingCode = PhoneLinkSecurity.randomPairingCode()
                pairingLockedUntil = Date().addingTimeInterval(Self.pairingLockout)
                return .json(429, ["ok": false, "message": "Too many wrong codes. Wait a moment, then use the new code on your TV."])
            }
            return .json(401, ["ok": false, "pairing": true, "message": "That code does not match the one on your TV."])
        }
        failedPairings = 0
        let session = PhoneLinkSecurity.randomToken()
        sessions.append(session)
        if sessions.count > Self.maxSessions { sessions.removeFirst(sessions.count - Self.maxSessions) }
        lastSeen = Date()
        phoneConnected = true
        return .json(["ok": true, "session": session])
    }

    private func stateJSON() -> [String: Any] {
        var out: [String: Any] = ["ok": true, "backup": BackupDesk.shared.isOpen]
        if let pendingText {
            out["text"] = ["id": pendingText.id, "prompt": pendingText.prompt, "secure": pendingText.isSecure]
        }
        return out
    }

    /// Holds a backup from the phone until the viewer confirms it on the TV.
    private func restore(_ body: Data) -> PhoneLinkResult {
        guard BackupDesk.shared.isOpen else { return .failure("Open Backup in Pier's settings on your TV first.") }
        do {
            BackupDesk.shared.waiting = try HarborBackup.decode(body)
            return .success("Now confirm it on your TV.")
        } catch { return .failure(error.localizedDescription) }
    }

    private func perform(_ path: String, _ body: [String: Any]) async -> PhoneLinkResult {
        func field(_ name: String, max: Int = 2048) -> String? {
            guard let raw = body[name] as? String else { return nil }
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty || value.count > max ? nil : value
        }

        switch path {
        case "/api/install":
            guard let link = field("url", max: 8192) else { return .failure("Paste the addon's install link first.") }
            let lower = link.lowercased()
            guard lower.hasPrefix("https://") || lower.hasPrefix("http://") || lower.hasPrefix("stremio://"),
                  !link.contains(where: { $0.isWhitespace }) else {
                return .failure("That is not an addon link. It should start with https:// or stremio://.")
            }
            return await PhoneLinkHandlers.installAddon(link)

        case "/api/manga":
            guard let link = field("url", max: 8192) else { return .failure("Paste the extension's link first.") }
            guard link.contains("://"), !link.contains(where: { $0.isWhitespace }) else {
                return .failure("That is not an extension link. It should start with https://.")
            }
            return await PhoneLinkHandlers.installMangaExtension(link)

        case "/api/text":
            guard let pendingText else { return .failure("The TV is not waiting for text. Choose Type on phone next to a field first.") }
            // A stale page must not fill a field it was not asked about.
            if let id = body["id"] as? String, id != pendingText.id { return .failure("The TV moved on. Try again.") }
            guard let raw = body["text"] as? String, raw.count <= 60_000 else { return .failure("Type something first.") }
            let text = raw.trimmingCharacters(in: .newlines)
            guard !text.isEmpty else { return .failure("Type something first.") }
            finishText(text)
            return .success("Sent to the TV")

        case "/api/key":
            guard let name = body["name"] as? String, let key = PhoneLinkKey(rawValue: name) else { return .failure("Unknown key.") }
            guard let raw = body["value"] as? String, raw.count <= 1024 else { return .failure("That key is too long.") }
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.contains(where: { $0.isNewline }) else { return .failure("A key is a single line.") }
            return await PhoneLinkHandlers.setKey(key.id, value)

        case "/api/playlist":
            let kind = body["kind"] as? String
            if kind == "xtream" {
                guard let server = field("server"), let username = field("username", max: 256), let password = field("password", max: 256) else {
                    return .failure("Fill in the server, username and password.")
                }
                let name = field("name", max: 80) ?? Self.hostName(server) ?? "Xtream"
                return await PhoneLinkHandlers.addPlaylist(PhoneLinkPlaylist(name: name, source: .xtream(server: server, username: username, password: password)))
            }
            guard kind == "m3u" else { return .failure("Unknown playlist type.") }
            guard let address = field("url", max: 4096) else { return .failure("Enter the playlist address.") }
            let lower = address.lowercased()
            guard lower.hasPrefix("http://") || lower.hasPrefix("https://"), URL(string: address) != nil else {
                return .failure("The playlist address should start with http:// or https://.")
            }
            let name = field("name", max: 80) ?? Self.hostName(address) ?? "Playlist"
            return await PhoneLinkHandlers.addPlaylist(PhoneLinkPlaylist(name: name, source: .m3u(url: address, epgURL: field("epg", max: 4096))))

        default:
            return .failure("Not found.")
        }
    }

    private static func hostName(_ address: String) -> String? {
        let withScheme = address.contains("://") ? address : "http://" + address
        return URL(string: withScheme)?.host
    }
}
