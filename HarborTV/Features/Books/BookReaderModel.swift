import SwiftUI
import Observation

/// What the reader is opened with.
struct BookReaderSession {
    var origin: BookShelfEntry.Origin
    var title: String
    var author: String?
    var cover: String?
    var reading: any BookReading
    /// Where to begin; nil for the first page.
    var place: BookPlace?
}

@MainActor @Observable
final class BookReaderModel {
    enum Phase: Equatable { case loading, ready, failed(String) }

    let session: BookReaderSession
    private(set) var phase = Phase.loading
    private(set) var part = 0
    private(set) var page = 0
    private(set) var layout: BookLayout?
    var look: BookLook { didSet { if look != oldValue { AppSettings.shared[.bookLook] = look; restyle() } } }
    var hudVisible = false
    let narrator = BookNarrator()
    var aloud: BookAloud { didSet { if aloud != oldValue { AppSettings.shared[.bookAloud] = aloud; narrator.restartSentence() } } }
    /// The sentence being read aloud, in letters of the part.
    private(set) var mark: NSRange?

    @ObservationIgnored private var size = CGSize.zero
    @ObservationIgnored private var documents: [Int: BookDocument] = [:]
    @ObservationIgnored private var layouts: [Int: BookLayout] = [:]
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var ahead: Task<Void, Never>?
    @ObservationIgnored private var saving: Task<Void, Never>?
    /// The place asked for, kept through a change of size so that it doesn't creep.
    @ObservationIgnored private var fraction = 0.0
    @ObservationIgnored private var landing = Landing.fraction(0)

    /// A book opened for the first time starts past the empty parts some files begin with.
    @ObservationIgnored private var skipsEmpty = false
    @ObservationIgnored private var emptyParts: Set<Int> = []

    /// The part the narrator was given, and how far into it the voice is. nil when it has to start at the page shown.
    @ObservationIgnored private var readPart: Int?
    @ObservationIgnored private var readLetter = 0

    private enum Landing { case fraction(Double), last, anchor(String) }

    init(session: BookReaderSession) {
        self.session = session
        look = AppSettings.shared[.bookLook]
        aloud = AppSettings.shared[.bookAloud]
        if let place = session.place.flatMap({ session.reading.resolve($0) }) {
            part = place.part
            landing = .fraction(place.fraction)
            fraction = place.fraction
        } else {
            skipsEmpty = true
        }
        narrator.onSentence = { [weak self] in self?.heard($0, begins: true) }
        narrator.onWord = { [weak self] in self?.heard($0, begins: false) }
        narrator.onEnd = { [weak self] in self?.readNextPart() }
    }

    var reading: any BookReading { session.reading }
    var pageCount: Int { layout?.pages.count ?? 0 }
    var heading: String? { reading.heading(part) }
    var place: BookPlace { BookPlace(part: part, href: nil, fraction: fraction) }
    var progress: Double { isAtEnd ? 1 : reading.overall(place) }
    var isAtEnd: Bool { phase == .ready && part == reading.partCount - 1 && page >= pageCount - 1 }

    // MARK: Opening

    func setSize(_ new: CGSize) {
        guard new != size, new.width > 0 else { return }
        size = new
        layouts = [:]
        if layout != nil { landing = .fraction(fraction) }
        show()
    }

    private var style: BookLayout.Style { .init(look: look, width: size.width, height: size.height) }

    private func restyle() {
        layouts = [:]
        landing = .fraction(fraction)
        show()
    }

    func retry() { show() }

    private func show() {
        guard size != .zero else { return }
        work?.cancel()
        ahead?.cancel()
        if let ready = layouts[part] { land(ready); return }
        // The old page stays while the new size is being set; only another part shows a spinner.
        if documents[part] == nil { phase = .loading }
        let wanted = part
        work = Task {
            do {
                let made = try await set(wanted)
                guard !Task.isCancelled, wanted == part else { return }
                land(made)
            } catch {
                guard !Task.isCancelled, wanted == part else { return }
                layout = nil
                phase = .failed(error.localizedDescription)
            }
        }
    }

    private func set(_ part: Int) async throws -> BookLayout {
        if let held = layouts[part] { return held }
        let reading = reading, style = style
        let held = documents[part]
        let (document, made, isEmpty) = try await Task.detached(priority: .userInitiated) {
            var document = try await { if let held { return held }; return try await reading.document(part) }()
            let isEmpty = document.isEmpty
            if isEmpty { document = BookDocument(blocks: [BookBlock(kind: .text, runs: [BookRun(text: "This part is empty.", italic: true)])]) }
            return (document, BookLayout(document, style: style), isEmpty)
        }.value
        try Task.checkCancellation()
        documents = documents.filter { abs($0.key - part) <= 2 }
        layouts = layouts.filter { abs($0.key - part) <= 2 }
        documents[part] = document
        if isEmpty { emptyParts.insert(part) }
        if style == self.style { layouts[part] = made }
        return made
    }

    private func land(_ new: BookLayout) {
        if skipsEmpty, emptyParts.contains(part), part < 5, part + 1 < reading.partCount { go(to: part + 1); return }
        skipsEmpty = false
        layout = new
        switch landing {
        case .fraction(let f): page = new.page(at: f)
        case .last: page = max(0, new.pages.count - 1); fraction = new.fraction(of: page)
        case .anchor(let name): page = new.page(anchor: name) ?? 0; fraction = new.fraction(of: page)
        }
        // Set anew while it is read aloud: the page with the words being said.
        if narrator.state != .off, readPart == part { page = new.page(letter: readLetter); fraction = new.fraction(of: page) }
        landing = .fraction(fraction)
        phase = .ready
        moved()
        // The next part is ready when its first page is asked for.
        let next = part + 1
        if next < reading.partCount { ahead = Task { _ = try? await set(next) } }
        if narrator.state != .off, readPart != part { readFromPage() }
    }

    // MARK: Moving

    func turn(forward: Bool) {
        guard phase == .ready else { return }
        if forward {
            if page + 1 < pageCount { page += 1; fraction = layout?.fraction(of: page) ?? 0; moved(); rereadFromPage() }
            else if part + 1 < reading.partCount { go(to: part + 1) }
        } else if page > 0 {
            page -= 1
            fraction = layout?.fraction(of: page) ?? 0
            moved()
            rereadFromPage()
        } else if part > 0 {
            quiet()
            part -= 1
            landing = .last
            show()
        }
    }

    func go(to part: Int, anchor: String? = nil) {
        guard (0..<reading.partCount).contains(part) else { return }
        quiet()
        self.part = part
        fraction = 0
        landing = anchor.map { .anchor($0) } ?? .fraction(0)
        show()
    }

    /// The line of the contents being read.
    var currentEntry: Int? {
        let entries = reading.contents
        guard let last = entries.lastIndex(where: { $0.part <= part }) else { return nil }
        guard entries[last].part == part, let layout else { return last }
        // Several chapters in one file: the last one that began by now.
        return entries.indices.last { i in
            entries[i].part < part || entries[i].part == part && (entries[i].anchor.flatMap { layout.page(anchor: $0) } ?? 0) <= page
        } ?? last
    }

    // MARK: Reading aloud

    var isReadingAloud: Bool { narrator.state != .off }
    /// For the choice of voices: what the part shown is written in.
    var language: String { isReadingAloud ? narrator.language : layout?.language ?? narrator.language }

    func toggleReadingAloud() {
        switch narrator.state {
        case .off: readFromPage()
        case .reading: narrator.pause()
        case .paused: narrator.resume()
        }
    }

    func stopReadingAloud() {
        narrator.stop()
        mark = nil
        readPart = nil
    }

    private func readFromPage() {
        guard phase == .ready, let layout, layout.starts.indices.contains(page) else { return }
        readPart = part
        readLetter = layout.starts[page]
        let sentences = emptyParts.contains(part) ? [] : layout.sentences(from: readLetter)
        narrator.read(sentences, language: layout.language ?? narrator.language)
    }
    /// The page was turned by hand: the voice goes along.
    private func rereadFromPage() {
        if isReadingAloud { readFromPage() }
    }
    /// Another part is on its way; the voice goes on when it is there.
    private func quiet() {
        guard isReadingAloud else { return }
        readPart = nil
        mark = nil
        narrator.silence()
    }

    private func heard(_ letters: NSRange, begins: Bool) {
        guard let layout, readPart == part else { return }
        if begins { mark = letters }
        readLetter = letters.location
        // The page follows the voice, in the middle of a sentence too.
        let here = layout.page(letter: letters.location)
        guard here != page else { return }
        page = here
        fraction = layout.fraction(of: here)
        moved()
    }

    private func readNextPart() {
        if part + 1 < reading.partCount { go(to: part + 1) } else { stopReadingAloud() }
    }

    // MARK: Keeping the place

    private func moved() {
        saving?.cancel()
        saving = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            keep()
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            await reading.report(reading.describe(place), finished: isAtEnd)
        }
    }

    private func keep() {
        var entry = BookShelfEntry(origin: session.origin, title: session.title, author: session.author, cover: session.cover,
                                   place: reading.describe(place), chapter: currentEntry.map { reading.contents[$0].title }, progress: progress)
        entry.finished = isAtEnd
        BookShelf.keep(entry)
    }

    func close() {
        work?.cancel()
        ahead?.cancel()
        saving?.cancel()
        stopReadingAloud()
        guard phase == .ready else { return }
        keep()
        let reading = reading, place = reading.describe(place), finished = isAtEnd
        Task { await reading.report(place, finished: finished) }
    }
}
