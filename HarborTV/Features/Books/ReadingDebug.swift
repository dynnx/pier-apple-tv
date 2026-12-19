#if DEBUG
import SwiftUI

/// Development aids for reading. Nothing here is in a release.
@MainActor
enum ReadingDebug {
    private static func value(_ name: String) -> String? { ProcessInfo.processInfo.environment[name]?.nilIfEmpty }

    static func run() {
        // `HARBOR_TEST_BOOK=<path of an EPUB>` opens it.
        if let path = value("HARBOR_TEST_BOOK") {
            Task {
                try? await Task.sleep(for: .seconds(4))
                do {
                    let book = try EPUBBook(file: URL(fileURLWithPath: path))
                    let item = BookItem(id: "debug~\(path)", serverId: "debug", title: book.title ?? "Test book", file: path)
                    let place = value("HARBOR_BOOK_FRESH") == nil ? BookShelf.entry(item.id)?.place : nil
                    BookReaderWindow.shared.open(BookReaderSession(origin: .book(item), title: item.title, author: book.author, reading: EPUBReading(item: item, book: book, catalog: nil), place: place))
                } catch { print("[Book] failed: \(error)") }
            }
        }
        // `HARBOR_TEST_MANGA_READ=<title>|<AniList id, or nothing to match by name>|<chapter>` finishes that chapter, as the reader does on its last page.
        if let wanted = value("HARBOR_TEST_MANGA_READ") {
            let parts = wanted.components(separatedBy: "|")
            guard parts.count == 3 else { return }
            Task {
                try? await Task.sleep(for: .seconds(6))
                var manga = MangaSummary(id: "debug::test~\(parts[0])", title: parts[0])
                manga.anilistID = Int(parts[1])
                let chapter = MangaChapter(id: "debug-\(parts[2])", number: parts[2], pages: 10, language: "en")
                MangaLibraryStore.shared.setRead(chapter, of: manga, false)
                MangaLibraryStore.shared.setRead(chapter, of: manga, true, push: false)
                try? await Task.sleep(for: .seconds(5))
                print("[Manga] waiting: \(AppSettings.shared[.mangaPending]), list: \(MangaTracking.shared.entry(for: manga.id)?.progress ?? -1)")
            }
        }
    }

    /// `HARBOR_BOOK_DO=<seconds>:<what>=<value>,…`: one step after the other in the open book, with what came of it.
    static func drive(_ model: BookReaderModel) async {
        for step in (value("HARBOR_BOOK_DO") ?? "").split(separator: ",") {
            let parts = step.split(separator: ":", maxSplits: 1).map(String.init)
            guard parts.count == 2, let wait = Double(parts[0]) else { return }
            guard (try? await Task.sleep(for: .seconds(wait))) != nil else { return }
            let pair = parts[1].split(separator: "=", maxSplits: 1).map(String.init), to = pair.count > 1 ? pair[1] : ""
            switch pair[0] {
            case "aloud": model.toggleReadingAloud()
            case "stop": model.stopReadingAloud()
            case "turn": model.turn(forward: to != "back")
            case "part": model.go(to: Int(to) ?? 0)
            case "speed": model.aloud.speed = Double(to) ?? 1
            case "voice": model.aloud.voices[model.language] = BookNarrator.voices(for: model.language).first { $0.name == to }?.identifier
            case "size": model.look.size = Int(to) ?? model.look.size
            case "menu": model.hudVisible.toggle()
            case "check": check(model)
            default: break
            }
            print("[Book] \(parts[1]) -> \(model.narrator.state), part \(model.part), page \(model.page + 1)/\(model.pageCount), mark \(model.mark.map { "\($0.location)+\($0.length)" } ?? "none"), speed \(model.aloud.speed), \(model.language)")
        }
    }

    /// The sentences of the part have to cover its text in order, and every box has to lie on the page.
    private static func check(_ model: BookReaderModel) {
        guard let layout = model.layout else { return }
        let all = layout.sentences(from: 0)
        var problems: [String] = []
        for (a, b) in zip(all, all.dropFirst()) where NSMaxRange(a.range) > b.range.location { problems.append("overlap at \(b.range.location)") }
        for (page, start) in layout.starts.enumerated() {
            if layout.page(letter: start) != page { problems.append("page \(page) starts elsewhere") }
            if let first = layout.sentences(from: start).first, first.range.location < start { problems.append("page \(page) begins before itself") }
        }
        for sentence in all {
            let pages = layout.page(letter: sentence.range.location)...layout.page(letter: NSMaxRange(sentence.range) - 1)
            let boxes = pages.flatMap { layout.boxes(sentence.range, on: $0) }
            if boxes.isEmpty { problems.append("no box: \(sentence.text.prefix(20))") }
        }
        print("[Book] check: \(all.count) sentences, \(layout.pages.count) pages, \(problems.isEmpty ? "all good" : problems.prefix(8).joined(separator: "; "))")
    }
}
#endif
