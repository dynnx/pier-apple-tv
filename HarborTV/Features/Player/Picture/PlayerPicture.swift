import Foundation

// Picture dials and "smart picture", after the desktop app's smart-picture-plan.ts. The desktop's larger
// upscalers (FSRCNNX, NNEDI3), RTX and SVP need a PC graphics card, so this keeps to what mpv's own renderer and one
// small sharpening shader can do on an Apple TV. Anime4K has its own file (PlayerAnime4K.swift).

/// The viewer's picture dials. Everything at 0 leaves the video as it is.
struct PlayerPicture: Codable, Hashable {
    /// -50…50
    var brightness = 0.0
    var contrast = 0.0
    var saturation = 0.0
    var gamma = 0.0
    var hue = 0.0
    /// 0…2
    var sharpness = 0.0

    var isNeutral: Bool { self == PlayerPicture() }

    init() {}
    init(brightness: Double = 0, contrast: Double = 0, saturation: Double = 0, gamma: Double = 0, hue: Double = 0, sharpness: Double = 0) {
        self.brightness = brightness; self.contrast = contrast; self.saturation = saturation
        self.gamma = gamma; self.hue = hue; self.sharpness = sharpness
    }
}

enum PlayerPictureDial: String, CaseIterable, Identifiable {
    case brightness, contrast, saturation, gamma, hue, sharpness
    var id: String { rawValue }

    var title: String {
        switch self {
        case .brightness: return "Brightness"
        case .contrast: return "Contrast"
        case .saturation: return "Color"
        case .gamma: return "Dark areas"
        case .hue: return "Tint"
        case .sharpness: return "Sharpness"
        }
    }
    var detail: String {
        switch self {
        case .brightness: return "Lifts or lowers the whole picture"
        case .contrast: return "The distance between dark and light"
        case .saturation: return "Stronger or calmer colors"
        case .gamma: return "Opens up or deepens the shadows (gamma)"
        case .hue: return "Turns all colors, for a picture with a wrong tint (hue)"
        case .sharpness: return "Crisper edges"
        }
    }
    var keyPath: WritableKeyPath<PlayerPicture, Double> {
        switch self {
        case .brightness: return \.brightness
        case .contrast: return \.contrast
        case .saturation: return \.saturation
        case .gamma: return \.gamma
        case .hue: return \.hue
        case .sharpness: return \.sharpness
        }
    }
    var range: ClosedRange<Double> { self == .sharpness ? 0...2 : -50...50 }
    var step: Double { self == .sharpness ? 0.1 : 2 }

    func label(_ value: Double) -> String {
        if abs(value) < 0.001 { return self == .sharpness ? "Off" : "0" }
        return self == .sharpness ? String(format: "%.0f%%", value * 100) : String(format: "%+.0f", value)
    }
}

/// One click looks (the desktop's presets).
struct PlayerPictureLook: Identifiable, Hashable {
    var id: String
    var name: String
    var detail: String
    var picture: PlayerPicture

    static let all: [PlayerPictureLook] = [
        PlayerPictureLook(id: "original", name: "Original", detail: "The video as it is", picture: PlayerPicture()),
        PlayerPictureLook(id: "dark", name: "Brighten dark movies", detail: "Shows more in night scenes",
                          picture: PlayerPicture(brightness: 4, gamma: 12)),
        PlayerPictureLook(id: "punchy", name: "Punchier color", detail: "Stronger colors and contrast",
                          picture: PlayerPicture(contrast: 8, saturation: 15)),
        PlayerPictureLook(id: "easy", name: "Easy on the eyes", detail: "A calmer picture for late evenings",
                          picture: PlayerPicture(brightness: -4, saturation: -5, gamma: -6)),
        PlayerPictureLook(id: "crisp", name: "Crisp", detail: "Sharper lines for anime and cartoons",
                          picture: PlayerPicture(saturation: 8, sharpness: 0.6)),
    ]
}

/// How much work the Apple TV may put into a better picture.
enum PlayerSmartPicture: String, Codable, CaseIterable, Identifiable {
    case off, light, balanced, max
    var id: String { rawValue }
    var label: String {
        switch self {
        case .off: return "Off"
        case .light: return "Light"
        case .balanced: return "Balanced"
        case .max: return "Strong"
        }
    }
    var detail: String {
        switch self {
        case .off: return "The video as it is"
        case .light: return "A touch of sharpness"
        case .balanced: return "Better scaling, smoother gradients and sharpness"
        case .max: return "The best scaling and smoothing. Asks the most of the Apple TV."
        }
    }
    var weaker: PlayerSmartPicture {
        switch self {
        case .max: return .balanced
        case .balanced: return .light
        case .light, .off: return .off
        }
    }
}

/// Source size classes of the desktop's plan.
enum PlayerPictureTier: String {
    case sd, hd, fhd, qhd, uhd

    init(width: Int, height: Int) {
        let long = Swift.max(width, height), short = Swift.min(width, height)
        if short < 577 && long < 1100 { self = .sd }
        else if short <= 720 || long <= 1280 { self = .hd }
        else if short <= 1080 || long <= 1920 { self = .fhd }
        else if short < 1450 { self = .qhd }
        else { self = .uhd }
    }
}

/// What the engine is told to do to the picture.
struct PlayerPictureOrders: Equatable {
    var picture = PlayerPicture()
    /// Renderer settings that smart picture turns on; the engine puts the old values back when they leave.
    var renderer: [String: String] = [:]
    /// Full paths of the Anime4K shaders to run, in order.
    var shaders: [String] = []
}

enum PlayerSmartPlan {
    /// Why smart picture does nothing for this video, when it does not.
    static func restReason(isLive: Bool, quality: PlayerVideoQuality, inPictureInPicture: Bool) -> String? {
        if isLive { return "Live TV plays without it, so channels stay smooth." }
        if quality == .performance { return "It rests while Scaling quality is set to Performance." }
        if inPictureInPicture { return "It rests in picture in picture." }
        return nil
    }

    static func orders(_ level: PlayerSmartPicture, dials: PlayerPicture, video: PlayerVideoParams, isAnime: Bool,
                       quality: PlayerVideoQuality) -> PlayerPictureOrders {
        var orders = PlayerPictureOrders(picture: dials)
        guard level != .off else { return orders }
        let tier = PlayerPictureTier(width: video.width, height: video.height)

        // A 4K video fills the screen dot for dot: nothing to scale, and it is sharp already.
        let base: Double = switch tier {
        case .sd: 0.35
        case .hd: 0.5
        case .fhd: 0.4
        case .qhd: 0.2
        case .uhd: 0
        }
        let strength: Double = switch level {
        case .off: 0
        case .light: 0.7
        case .balanced: 1
        case .max: 1.25
        }
        let wanted = base == 0 ? 0 : base * strength + (isAnime ? 0.15 : 0)
        orders.picture.sharpness = min(2, dials.sharpness + (wanted * 20).rounded() / 20)
        guard level != .light else { return orders }

        // The "Quality" scaling setting already uses the best scalers.
        if tier != .uhd, quality != .quality {
            let scaler = level == .max ? "ewa_lanczossharp" : "spline36"
            orders.renderer["scale"] = scaler
            orders.renderer["cscale"] = level == .max ? "spline36" : "bilinear"
            orders.renderer["sigmoid-upscaling"] = "yes"
        }
        orders.renderer["dither-depth"] = "auto"
        // Banding is worst in flat anime skies and in small, heavily compressed files.
        if isAnime || tier != .uhd || level == .max {
            orders.renderer["deband"] = "yes"
            orders.renderer["deband-iterations"] = isAnime && level == .max ? "2" : "1"
            orders.renderer["deband-threshold"] = isAnime ? "40" : "32"
            orders.renderer["deband-range"] = isAnime ? "20" : "16"
            orders.renderer["deband-grain"] = isAnime ? "6" : "4"
        }
        return orders
    }
}

/// Watches the frames that come too late while smart picture works (the desktop's smart-guard.ts): more than one in
/// twenty over two windows in a row means it is too much for this video.
struct PlayerPictureGuard {
    private static let settle = 4.0, window = 8.0, limit = 0.05
    private var startedAt: Date?
    private var dropped = 0, decoderDropped = 0
    private var badWindows = 0

    /// Start over: the settings, the speed or the position changed.
    mutating func reset() { self = PlayerPictureGuard() }

    /// True when smart picture should go down a step.
    mutating func check(_ state: PlayerEngineState, now: Date) -> Bool {
        guard !state.paused, !state.pausedForCache, !state.seeking, abs(state.speed - 1) < 0.01, state.fps > 5 else {
            startedAt = nil
            return false
        }
        guard let startedAt else {
            startedAt = now.addingTimeInterval(Self.settle)
            return false
        }
        let elapsed = now.timeIntervalSince(startedAt)
        if elapsed < 0 {
            dropped = state.droppedFrames
            decoderDropped = state.decoderDroppedFrames
            return false
        }
        guard elapsed >= Self.window else { return false }
        let late = state.droppedFrames - dropped
        let decoder = state.decoderDroppedFrames - decoderDropped
        dropped = state.droppedFrames
        decoderDropped = state.decoderDroppedFrames
        self.startedAt = now
        // Frames the decoder could not keep up with have nothing to do with the picture settings.
        badWindows = decoder == 0 && Double(late) > state.fps * elapsed * Self.limit ? badWindows + 1 : 0
        return badWindows >= 2
    }
}
