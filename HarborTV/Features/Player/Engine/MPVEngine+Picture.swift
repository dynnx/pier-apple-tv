import Foundation
import Libmpv

/// What smart picture changed and what was there before. Command queue only.
final class MPVPictureMemory: @unchecked Sendable {
    var previous: [String: String] = [:]
    var sharpness = 0.0
    var shaders: [String] = []
}

extension MPVEngine {
    /// Picture dials and smart picture's renderer settings. Settings that are no longer wanted get their old value back.
    func applyPicture(_ orders: PlayerPictureOrders) {
        let memory = pictureMemory
        performOnCore { handle in
            func set(_ name: String, _ value: String) {
                let status = mpv_set_property_string(handle, name, value)
                #if DEBUG
                if status < 0 { print("[Picture] \(name)=\(value) failed: \(String(cString: mpv_error_string(status)))") }
                #endif
            }
            let picture = orders.picture
            set("brightness", String(format: "%.0f", picture.brightness))
            set("contrast", String(format: "%.0f", picture.contrast))
            set("saturation", String(format: "%.0f", picture.saturation))
            set("gamma", String(format: "%.0f", picture.gamma))
            set("hue", String(format: "%.0f", picture.hue))

            if picture.sharpness != memory.sharpness || orders.shaders != memory.shaders {
                memory.sharpness = picture.sharpness
                memory.shaders = orders.shaders
                var shaders = orders.shaders
                if picture.sharpness > 0, let shader = MPVSharpenShader.path {
                    set("glsl-shader-opts", String(format: "harbor_sharpness=%.2f", picture.sharpness))
                    shaders.append(shader)
                }
                set("glsl-shaders", shaders.joined(separator: ":"))
            }

            for (name, value) in memory.previous where orders.renderer[name] == nil {
                set(name, value)
                memory.previous[name] = nil
            }
            for (name, value) in orders.renderer {
                if memory.previous[name] == nil, let old = mpv_get_property_string(handle, name) {
                    memory.previous[name] = String(cString: old)
                    mpv_free(old)
                }
                set(name, value)
            }
        }
    }

    /// Where the second subtitle sits, in mpv's percent of the picture height (0 is the top edge).
    func setSecondSubtitlePosition(_ percent: Double) {
        setStringProperty("secondary-sub-pos", String(format: "%.1f", min(150, max(0, percent))))
    }

    /// An audio filter chain, or nil for the sound as it is.
    func setSoundFilter(_ filter: String?) { setStringProperty("af", filter ?? "") }
}

/// Harbor's sharpening shader. mpv reads shaders from files, so it is written out once.
private enum MPVSharpenShader {
    static let path: String? = {
        guard let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let file = folder.appendingPathComponent("harbor-sharpen.glsl")
        do {
            try source.write(to: file, atomically: true, encoding: .utf8)
            return file.path
        } catch { return nil }
    }()

    /// Pushes a pixel away from the average of its four neighbours. Flat areas are left alone, so noise is not
    /// sharpened, and the result stays close to the neighbours' range, so edges get no bright rim.
    private static let source = """
        //!PARAM harbor_sharpness
        //!DESC How much sharper
        //!TYPE float
        //!MINIMUM 0.0
        //!MAXIMUM 2.0
        0.5

        //!HOOK LUMA
        //!BIND HOOKED
        //!DESC Harbor sharpening

        vec4 hook() {
            vec4 pixel = HOOKED_tex(HOOKED_pos);
            float c = pixel.x;
            float l = HOOKED_texOff(vec2(-1.0, 0.0)).x;
            float r = HOOKED_texOff(vec2(1.0, 0.0)).x;
            float u = HOOKED_texOff(vec2(0.0, -1.0)).x;
            float d = HOOKED_texOff(vec2(0.0, 1.0)).x;
            float low = min(c, min(min(l, r), min(u, d)));
            float high = max(c, max(max(l, r), max(u, d)));
            float range = high - low;
            float amount = harbor_sharpness * smoothstep(0.006, 0.03, range);
            float slack = 0.2 * range * harbor_sharpness;
            pixel.x = clamp(c + (c - 0.25 * (l + r + u + d)) * amount, low - slack, high + slack);
            return pixel;
        }
        """
}
