import Foundation

// Anime4K, with the desktop app's modes (anime4k-modes.ts). The desktop can also run the larger "VL" kernels and fetch
// FSRCNNX, NNEDI3 and others; those ask for a PC graphics card. An Apple TV runs the medium and small kernels.

/// Upscaling made for anime, done while the video plays.
enum PlayerAnime4K: String, Codable, CaseIterable, Identifiable {
    case off, a = "A", b = "B", c = "C", aa = "AA", bb = "BB", ca = "CA"
    var id: String { rawValue }

    var label: String {
        switch self {
        case .off: return "Off"
        case .a: return "Mode A"
        case .b: return "Mode B"
        case .c: return "Mode C"
        case .aa: return "Mode A+A"
        case .bb: return "Mode B+B"
        case .ca: return "Mode C+A"
        }
    }
    var detail: String {
        switch self {
        case .off: return "The video as it is"
        case .a: return "Restore and upscale. The best all-rounder for most anime."
        case .b: return "Softer restore. Kinder to compressed or noisy sources."
        case .c: return "Denoise and upscale. Cleanest on already sharp video."
        case .aa: return "Double restore. Sharpest detail, for high-quality sources."
        case .bb: return "Double soft restore. For heavy compression artifacts."
        case .ca: return "Denoise, then restore. Balanced cleanup and detail."
        }
    }

    /// How much of it runs: less when frames came too late.
    enum Strength { case full, light, none
        var weaker: Strength { self == .full ? .light : .none }
    }

    /// The shader files, in order.
    func files(_ strength: Strength) -> [String] {
        guard self != .off, strength != .none else { return [] }
        let clamp = "Clamp_Highlights", down = ["AutoDownscalePre_x2", "AutoDownscalePre_x4"], second = "Upscale_CNN_x2_S"
        if strength == .light {
            switch self {
            case .off: return []
            case .a, .aa: return [clamp, "Restore_CNN_S", second]
            case .b, .bb: return [clamp, "Restore_CNN_Soft_S", second]
            case .c, .ca: return [clamp, second]
            }
        }
        switch self {
        case .off: return []
        case .a: return [clamp, "Restore_CNN_M", "Upscale_CNN_x2_M"] + down + [second]
        case .b: return [clamp, "Restore_CNN_Soft_M", "Upscale_CNN_x2_M"] + down + [second]
        case .c: return [clamp, "Upscale_Denoise_CNN_x2_M"] + down + [second]
        case .aa: return [clamp, "Restore_CNN_M", "Upscale_CNN_x2_M", "Restore_CNN_S"] + down + [second]
        case .bb: return [clamp, "Restore_CNN_Soft_M", "Upscale_CNN_x2_M"] + down + ["Restore_CNN_Soft_S", second]
        case .ca: return [clamp, "Upscale_Denoise_CNN_x2_M"] + down + ["Restore_CNN_S", second]
        }
    }

    static func path(_ name: String) -> String? {
        Bundle.main.path(forResource: "Anime4K_" + name, ofType: "glsl", inDirectory: "Shaders")
    }

    /// Why it does nothing for this video, when it does not.
    static func restReason(isLive: Bool, video: PlayerVideoParams?, inPictureInPicture: Bool) -> String? {
        if isLive { return "Live TV plays without it, so channels stay smooth." }
        if inPictureInPicture { return "It rests in picture in picture." }
        guard let video else { return nil }
        if video.isHDR { return "It rests for HDR video, which it was not made for." }
        if min(video.width, video.height) > 1100 || max(video.width, video.height) > 2000 { return "This video is sharper than 1080p already, so there is nothing to upscale." }
        return nil
    }
}

extension SettingKey where Value == PlayerAnime4K {
    static let playerAnime4K = SettingKey("player.anime4k", default: PlayerAnime4K.off)
}
extension SettingKey where Value == Bool {
    static let playerAnime4KAnimeOnly = SettingKey("player.anime4kAnimeOnly", default: true)
}
