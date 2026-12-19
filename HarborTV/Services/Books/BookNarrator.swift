import AVFoundation
import NaturalLanguage
import Observation

/// What the reader hears: the speed and, for each language, the voice.
struct BookAloud: Codable, Hashable, Sendable {
    /// Times the usual speed.
    static let speeds = [0.8, 1, 1.25, 1.5, 1.75, 2]
    var speed = 1.0
    /// Language ("en") → the voice's identifier. Without one the Apple TV picks.
    var voices: [String: String] = [:]

    /// Apple's scale isn't linear: its 0.5 is the usual speed. Measured with the system voices.
    var rate: Float {
        let scale: [(Double, Float)] = [(0.8, 0.35), (1, 0.5), (1.25, 0.545), (1.5, 0.59), (1.75, 0.635), (2, 0.67)]
        return scale.min { abs($0.0 - speed) < abs($1.0 - speed) }?.1 ?? 0.5
    }
    static func label(_ speed: Double) -> String { speed.formatted(.number.precision(.fractionLength(0...2)).locale(Locale(identifier: "en_US"))) + "×" }
}

extension SettingKey where Value == BookAloud {
    static var bookAloud: SettingKey { SettingKey("books.aloud", default: BookAloud()) }
}

/// Reads sentences aloud with the voices of the Apple TV, one after the other.
@MainActor @Observable
final class BookNarrator: NSObject {
    enum State { case off, reading, paused }

    private(set) var state = State.off
    /// Of the words being read, as far as it is known ("en").
    private(set) var language = "en"

    /// The sentence that begins, in letters of the part.
    @ObservationIgnored var onSentence: ((NSRange) -> Void)?
    /// The word that is said next, in letters of the part.
    @ObservationIgnored var onWord: ((NSRange) -> Void)?
    /// Everything given was read.
    @ObservationIgnored var onEnd: (() -> Void)?

    @ObservationIgnored private let synthesizer = AVSpeechSynthesizer()
    @ObservationIgnored private var sentences: [BookSentence] = []
    @ObservationIgnored private var next = 0
    @ObservationIgnored private var current: (said: AVSpeechUtterance, sentence: BookSentence)?
    @ObservationIgnored private var interruption: NSObjectProtocol?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    // MARK: Control

    /// Starts over with these sentences; nothing of the old ones is said any more.
    func read(_ sentences: [BookSentence], language: String) {
        silence()
        self.sentences = sentences
        self.language = language
        next = 0
        // Paused, it only moves to the new place.
        if state == .paused, let first = sentences.first { onSentence?(first.range); return }
        if state == .off { begin() }
        state = .reading
        say()
    }

    func pause() {
        guard state == .reading else { return }
        state = .paused
        synthesizer.pauseSpeaking(at: .immediate)
    }

    func resume() {
        guard state == .paused else { return }
        state = .reading
        // Nothing is held when the sentence was dropped in the meantime (another voice, another page).
        if current == nil { say() } else { synthesizer.continueSpeaking() }
    }

    func stop() {
        guard state != .off else { return }
        state = .off
        silence()
        sentences = []
        if let interruption { NotificationCenter.default.removeObserver(interruption) }
        interruption = nil
        Task.detached { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
    }

    /// Another speed or voice: the sentence being read begins again with it.
    func restartSentence() {
        guard state != .off, current != nil else { return }
        silence()
        next = max(0, next - 1)
        if state == .reading { say() }
    }

    /// Says nothing until it is given something else to read.
    func silence() {
        // Cleared first, so that the end of the old sentence isn't taken for the end of this one.
        current = nil
        if synthesizer.isSpeaking || synthesizer.isPaused { synthesizer.stopSpeaking(at: .immediate) }
    }

    private func begin() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio)
        try? session.setActive(true)
        interruption = NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            guard note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue else { return }
            MainActor.assumeIsolated { self?.pause() }
        }
    }

    private func say() {
        guard sentences.indices.contains(next) else {
            current = nil
            onEnd?()
            return
        }
        let sentence = sentences[next], aloud = AppSettings.shared[.bookAloud]
        next += 1
        let utterance = AVSpeechUtterance(string: sentence.text)
        utterance.rate = aloud.rate
        utterance.voice = Self.voice(for: language, chosen: aloud.voices[language])
        utterance.postUtteranceDelay = sentence.endsParagraph ? 0.35 : 0
        #if DEBUG
        if ProcessInfo.processInfo.environment["HARBOR_SILENT"] != nil { utterance.volume = 0 }
        #endif
        current = (utterance, sentence)
        onSentence?(sentence.range)
        synthesizer.speak(utterance)
    }

    // MARK: Voices

    /// The voices that can read a language, best first.
    static func voices(for language: String) -> [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices()
            // The joke voices (bells, whispers) read nobody a book.
            .filter { $0.language.hasPrefix(language) && !$0.voiceTraits.contains(.isNoveltyVoice) && !$0.identifier.contains("eloquence") }
            .sorted { ($1.quality.rawValue, $0.name, $0.language) < ($0.quality.rawValue, $1.name, $1.language) }
    }
    static func voice(for language: String, chosen: String?) -> AVSpeechSynthesisVoice? {
        if let chosen, let voice = AVSpeechSynthesisVoice(identifier: chosen) { return voice }
        // The viewer's own kind of the language, when that is what they speak.
        let mine = Locale.preferredLanguages.first { $0.hasPrefix(language) }
        return mine.flatMap { AVSpeechSynthesisVoice(language: $0) } ?? AVSpeechSynthesisVoice(language: language) ?? voices(for: language).first
    }
    static func label(_ voice: AVSpeechSynthesisVoice) -> String {
        let place = Locale(identifier: voice.language).region.flatMap { Locale(identifier: "en_US").localizedString(forRegionCode: $0.identifier) }
        let quality: String? = switch voice.quality { case .enhanced: "Enhanced"; case .premium: "Premium"; default: nil }
        return [voice.name, place, quality].compactMap { $0 }.joined(separator: ", ")
    }

    /// The language a text is written in; nil when there is too little of it to tell.
    nonisolated static func language(of text: String) -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(String(text.prefix(4000)))
        guard let (found, sure) = recognizer.languageHypotheses(withMaximum: 1).first, sure > 0.5 else { return nil }
        return found.rawValue.split(separator: "-").first.map(String.init)
    }
}

extension BookNarrator: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString range: NSRange, utterance: AVSpeechUtterance) {
        let said = ObjectIdentifier(utterance)
        Task { @MainActor in
            guard let current, ObjectIdentifier(current.said) == said, state == .reading else { return }
            onWord?(NSRange(location: current.sentence.range.location + range.location, length: range.length))
        }
    }
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let said = ObjectIdentifier(utterance)
        Task { @MainActor in
            guard let current, ObjectIdentifier(current.said) == said, state != .off else { return }
            self.current = nil
            if state == .reading { say() }
        }
    }
}

/// A sentence of a part, and where it is in it.
struct BookSentence: Hashable, Sendable {
    var text: String
    /// In letters from the start of the part. Pictures count as one.
    var range: NSRange
    var endsParagraph: Bool
}
