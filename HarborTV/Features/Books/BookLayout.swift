import UIKit
import CoreText

/// A part of a book set in type and cut into pages. Made away from the main thread; nothing in it changes afterwards.
final class BookLayout: @unchecked Sendable {
    struct Style: Hashable, Sendable {
        var look = BookLook()
        var width: CGFloat
        var height: CGFloat
        var ink: UIColor { look.paper.ink }
    }
    enum Page: Equatable {
        case text(section: Int, range: NSRange)
        case image(String)
    }

    let pages: [Page]
    /// Where each page begins, in letters from the start of the part. Pictures count as one.
    let starts: [Int]
    /// Letters in the whole part.
    let length: Int
    private let sections: [NSAttributedString]
    private let setters: [CTFramesetter]
    /// Where each section begins, in letters from the start of the part.
    private let sectionStarts: [Int]
    private let blockStarts: [Int]
    private let anchors: [String: Int]
    private let size: CGSize

    private static let isHeading = NSAttributedString.Key("harbor.heading")

    init(_ document: BookDocument, style: Style) {
        size = CGSize(width: style.width, height: style.height)
        anchors = document.anchors
        var pages: [Page] = [], starts: [Int] = [], blockStarts: [Int] = [], sectionStarts: [Int] = []
        var sections: [NSAttributedString] = [], setters: [CTFramesetter] = []
        var offset = 0
        var text = NSMutableAttributedString()

        func flush() {
            defer { text = NSMutableAttributedString() }
            guard text.length > 0 else { return }
            let start = offset - text.length
            // No empty line at the end: it could take a page of its own.
            let whole = NSMutableAttributedString(attributedString: text)
            whole.deleteCharacters(in: NSRange(location: whole.length - 1, length: 1))
            let setter = CTFramesetterCreateWithAttributedString(whole)
            for range in Self.cut(whole, setter, CGSize(width: style.width, height: style.height)) {
                pages.append(.text(section: sections.count, range: range))
                starts.append(start + range.location)
            }
            sections.append(whole)
            sectionStarts.append(start)
            setters.append(setter)
        }

        for block in document.blocks {
            if case .image(let address) = block.kind {
                flush()
                blockStarts.append(offset)
                pages.append(.image(address))
                starts.append(offset)
                offset += 1
            } else {
                blockStarts.append(offset)
                let made = Self.set(block, style: style, first: text.length == 0)
                text.append(made)
                offset += made.length
            }
        }
        flush()
        self.pages = pages
        self.starts = starts
        self.sectionStarts = sectionStarts
        self.blockStarts = blockStarts
        self.sections = sections
        self.setters = setters
        length = max(1, offset)
    }

    // MARK: Places

    func page(at fraction: Double) -> Int {
        let letter = Int((fraction * Double(length)).rounded())
        return max(0, (starts.firstIndex { $0 > letter } ?? starts.count) - 1)
    }
    func page(anchor: String) -> Int? {
        guard let block = anchors[anchor], blockStarts.indices.contains(block) else { return nil }
        return max(0, (starts.firstIndex { $0 > blockStarts[block] } ?? starts.count) - 1)
    }
    func fraction(of page: Int) -> Double { starts.indices.contains(page) ? Double(starts[page]) / Double(length) : 0 }

    /// The page a letter is on.
    func page(letter: Int) -> Int { max(0, (starts.firstIndex { $0 > letter } ?? starts.count) - 1) }

    /// What is to be read aloud from a letter on, sentence by sentence. Of a sentence that began before it, the rest.
    func sentences(from letter: Int) -> [BookSentence] {
        var out: [BookSentence] = []
        for (index, section) in sections.enumerated() {
            let start = sectionStarts[index], text = section.string as NSString
            guard start + text.length > letter else { continue }
            text.enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: .bySentences) { _, range, enclosing, _ in
                let skipped = max(0, letter - start - range.location)
                guard skipped < range.length else { return }
                let range = NSRange(location: range.location + skipped, length: range.length - skipped)
                let sentence = text.substring(with: range)
                // The line between two scenes has nothing to say.
                guard sentence.rangeOfCharacter(from: .alphanumerics) != nil else { return }
                let end = NSMaxRange(enclosing)
                let breaks = end >= text.length || "\n\u{2029}".contains(text.substring(with: NSRange(location: end - 1, length: 1)))
                out.append(BookSentence(text: sentence, range: NSRange(location: start + range.location, length: range.length), endsParagraph: breaks))
            }
        }
        return out
    }
    var language: String? { BookNarrator.language(of: sections.max { $0.length < $1.length }?.string ?? "") }

    /// The boxes around the lines of a stretch of text, from the page's top left corner.
    func boxes(_ letters: NSRange, on page: Int) -> [CGRect] {
        guard pages.indices.contains(page), case .text(let section, let range) = pages[page] else { return [] }
        let wanted = NSIntersectionRange(NSRange(location: letters.location - sectionStarts[section], length: letters.length), range)
        guard wanted.length > 0 else { return [] }
        let frame = frame(section, range)
        let lines = CTFrameGetLines(frame) as! [CTLine]
        var origins = [CGPoint](repeating: .zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRange(), &origins)
        return zip(lines, origins).compactMap { line, origin in
            let held = CTLineGetStringRange(line)
            let part = NSIntersectionRange(wanted, NSRange(location: held.location, length: held.length))
            guard part.length > 0 else { return nil }
            var ascent: CGFloat = 0, descent: CGFloat = 0
            let width = CTLineGetTypographicBounds(line, &ascent, &descent, nil) - CTLineGetTrailingWhitespaceWidth(line)
            let a = CTLineGetOffsetForStringIndex(line, part.location, nil), b = CTLineGetOffsetForStringIndex(line, NSMaxRange(part), nil)
            let left = min(a, b), right = min(max(a, b), CGFloat(width))
            guard right > left else { return nil }
            return CGRect(x: origin.x + left, y: size.height - origin.y - ascent, width: right - left, height: ascent + descent)
        }
    }

    /// The words of a page, for VoiceOver.
    func words(on page: Int) -> String {
        guard pages.indices.contains(page), case .text(let section, let range) = pages[page] else { return "" }
        return (sections[section].string as NSString).substring(with: range)
    }

    private func frame(_ section: Int, _ range: NSRange) -> CTFrame {
        CTFramesetterCreateFrame(setters[section], CFRange(location: range.location, length: range.length), CGPath(rect: CGRect(origin: .zero, size: size), transform: nil), nil)
    }

    /// Draws a page with its top left corner at the origin.
    func draw(_ page: Int, in context: CGContext) {
        guard pages.indices.contains(page), case .text(let section, let range) = pages[page] else { return }
        let frame = frame(section, range)
        context.saveGState()
        context.textMatrix = .identity
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        CTFrameDraw(frame, context)
        context.restoreGState()
    }

    // MARK: Setting

    private static func cut(_ text: NSAttributedString, _ setter: CTFramesetter, _ size: CGSize) -> [NSRange] {
        let path = CGPath(rect: CGRect(origin: .zero, size: size), transform: nil)
        var out: [NSRange] = [], at = 0
        while at < text.length {
            let frame = CTFramesetterCreateFrame(setter, CFRange(location: at, length: 0), path, nil)
            var taken = CTFrameGetVisibleStringRange(frame).length
            // Nothing fits: one letter wider than the page. Move on instead of going round forever.
            if taken <= 0 { taken = 1 }
            // A heading at the bottom belongs with what follows.
            if at + taken < text.length {
                var range = NSRange()
                if text.attribute(isHeading, at: at + taken - 1, longestEffectiveRange: &range, in: NSRange(location: 0, length: text.length)) != nil, range.location > at {
                    taken = range.location - at
                }
            }
            out.append(NSRange(location: at, length: taken))
            at += taken
        }
        return out
    }

    private static func set(_ block: BookBlock, style: Style, first: Bool) -> NSAttributedString {
        let size = CGFloat(style.look.size)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineHeightMultiple = 1.28
        paragraph.paragraphSpacing = size * 0.62
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.alignment = block.centered ? .center : .natural
        var base = size, bold = false, italic = false, ink = style.ink
        var words = block.runs
        var heading = false
        switch block.kind {
        case .heading(let level):
            heading = true
            base = size * [1.55, 1.38, 1.22, 1.1, 1.05, 1][min(5, max(0, level - 1))]
            bold = true
            paragraph.lineHeightMultiple = 1.12
            paragraph.paragraphSpacingBefore = first ? 0 : size * 0.9
            paragraph.paragraphSpacing = size * 0.75
        case .quote:
            italic = true
            paragraph.firstLineHeadIndent = size * 1.2
            paragraph.headIndent = size * 1.2
            paragraph.tailIndent = -size * 1.2
        case .item(let mark):
            let indent = size * 1.3
            paragraph.headIndent = indent
            paragraph.tabStops = [NSTextTab(textAlignment: .left, location: indent)]
            paragraph.defaultTabInterval = indent
            paragraph.paragraphSpacing = size * 0.35
            words.insert(BookRun(text: mark + "\t"), at: 0)
        case .verbatim:
            paragraph.alignment = .left
        case .rule:
            words = [BookRun(text: "*   *   *")]
            paragraph.alignment = .center
            paragraph.paragraphSpacingBefore = size * 0.3
            ink = ink.withAlphaComponent(0.5)
        case .text, .image: break
        }
        let out = NSMutableAttributedString()
        for run in words {
            let text = run.text.replacingOccurrences(of: "\n", with: "\u{2028}")
            out.append(NSAttributedString(string: text, attributes: [.font: font(style.look.face, base, bold: bold || run.bold, italic: italic != run.italic, mono: block.kind == .verbatim)]))
        }
        out.append(NSAttributedString(string: "\n", attributes: [.font: font(style.look.face, base, bold: bold, italic: false, mono: false)]))
        let all = NSRange(location: 0, length: out.length)
        out.addAttributes([.paragraphStyle: paragraph, NSAttributedString.Key(kCTForegroundColorAttributeName as String): ink.cgColor], range: all)
        if heading { out.addAttribute(isHeading, value: true, range: all) }
        return out
    }

    private static func font(_ face: BookLook.Face, _ size: CGFloat, bold: Bool, italic: Bool, mono: Bool) -> UIFont {
        if mono { return .monospacedSystemFont(ofSize: size * 0.82, weight: bold ? .bold : .regular) }
        var descriptor = UIFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular).fontDescriptor
        let design: UIFontDescriptor.SystemDesign = switch face { case .serif: .serif; case .sans: .default; case .rounded: .rounded }
        descriptor = descriptor.withDesign(design) ?? descriptor
        if italic { descriptor = descriptor.withSymbolicTraits(descriptor.symbolicTraits.union(.traitItalic)) ?? descriptor }
        return UIFont(descriptor: descriptor, size: size)
    }
}

extension BookLook.Paper {
    var ink: UIColor {
        switch self {
        case .night: return UIColor(white: 0.82, alpha: 1)
        case .dusk: return UIColor(white: 0.88, alpha: 1)
        case .sepia: return UIColor(red: 0.25, green: 0.18, blue: 0.11, alpha: 1)
        case .paper: return UIColor(white: 0.1, alpha: 1)
        }
    }
    var ground: UIColor {
        switch self {
        case .night: return .black
        case .dusk: return UIColor(red: 0.12, green: 0.12, blue: 0.14, alpha: 1)
        case .sepia: return UIColor(red: 0.93, green: 0.87, blue: 0.76, alpha: 1)
        // Full white is too bright on a television in the evening.
        case .paper: return UIColor(white: 0.93, alpha: 1)
        }
    }
}
