import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

/// Reads the text in an image (PNG, JPEG, HEIC, TIFF, GIF, screenshots) or every page of a
/// PDF with Vision, on this Mac (D150, D190). Synchronous, so the CLI and `Interchange` can
/// import images like any other file; the app calls it off the main thread.
public enum ImageText {
    /// The longest page side a PDF renders at before recognition.
    static let pdfSide: CGFloat = 2400
    /// Pages read from one PDF or multi-page TIFF; the import report counts the rest.
    public static let maxPages = 100

    /// Vision's two text recognisers. The outline rules were tuned on the accurate one
    /// (D482); the fast one reads more roughly, and stands in when the accurate one fails
    /// (D733).
    public enum Recogniser: Sendable { case accurate, fast }

    /// A line of text as a recogniser gives it. Boxes are normalised, with the origin at the
    /// bottom left; `part` is the box of part of the text.
    public struct Line {
        public var text: String
        public var confidence: Double
        public var box: CGRect
        public var part: (Range<String.Index>) -> CGRect?

        public init(
            _ text: String, confidence: Double = 1, box: CGRect,
            part: @escaping (Range<String.Index>) -> CGRect? = { _ in nil }
        ) {
            self.text = text
            self.confidence = confidence
            self.box = box
            self.part = part
        }
    }

    /// Reads the lines of a picture with the recogniser asked for. Vision in the app; tests
    /// pass one that fails (OPN-331).
    public typealias Recognise = @Sendable (CGImage, Recogniser) throws -> [Line]

    /// Each page's text: a picture is one page, a PDF or multi-page TIFF up to `maxPages`.
    /// `progress` gets (0, pages to read) once the source is open, so page counts show from
    /// the first page (D238), then (pages read, pages to read) after each page. Checks for
    /// cancellation between pages. `page` reads a rendered page (and its index) in place of
    /// Vision: tests of paging and progress pass their own (OPN-296). `recognise` stands in
    /// for Vision's recognisers alone.
    ///
    /// When the accurate recogniser fails, the fast one reads that page and the rest: once it
    /// fails, the accurate one fails every request until the app is relaunched (OPN-296).
    /// Pages already read stay as they are (D733).
    public static func recognize(
        _ data: Data, name: String, progress: (@Sendable (Int, Int) -> Void)? = nil,
        page read: (@Sendable (CGImage, Int) throws -> RecognisedImage)? = nil, recognise: Recognise? = nil
    ) throws -> [RecognisedImage] {
        let source = try Source(data, name: name)
        let recognise = recognise ?? { try vision($0, $1) }
        let count = min(source.count, maxPages)
        progress?(0, count)
        var recogniser = Recogniser.accurate
        func text(_ image: CGImage) throws -> RecognisedImage {
            if recogniser == .accurate {
                do {
                    return try recognize(image, with: .accurate, by: recognise)
                } catch {
                    recogniser = .fast
                }
            }
            do {
                var page = try recognize(image, with: .fast, by: recognise)
                page.fast = true
                return page
            } catch {
                throw failed(name, error)
            }
        }
        var pages: [RecognisedImage] = []
        for i in 0..<count {
            try Task.checkCancellation()
            let image = try source.image(i, name: name)
            var page = try read?(image, i) ?? text(image)
            page.page = i + 1
            page.pages = source.count
            pages.append(page)
            progress?(i + 1, count)
        }
        return pages
    }

    /// Neither recogniser could read `name`: only a relaunch brings Vision's back (D733).
    static func failed(_ name: String, _ error: (any Error)? = nil) -> ImportError {
        let why = error.map { " (\($0.localizedDescription))" } ?? ""
        return .invalid(name, "text recognition failed\(why). Quit and reopen OpenNexus, then try again.")
    }

    /// Text this many pixels tall or smaller is read again at twice the size: Vision
    /// misreads small text (it read 20 px labels backwards, and dropped some).
    static let smallText = 22.0

    static func recognize(
        _ image: CGImage, with recogniser: Recogniser, by recognise: @escaping Recognise
    ) throws -> RecognisedImage {
        let w = Double(image.width)
        let h = Double(image.height)
        let ink = InkMap(image)
        // A photo's ink isn't lines (as for tracing in `Builder`): its marks all stay.
        let lines = ink.flatMap { $0.coverage < 0.3 ? $0 : nil }
        var boxes = try read(image, with: recogniser, by: recognise, width: w, height: h, ink: lines)
        if !boxes.isEmpty, Builder.median(boxes.map(\.height)) <= smallText, let big = doubled(image) {
            boxes = try read(big, with: recogniser, by: recognise, width: w, height: h, ink: lines)
        }
        return RecognisedImage(width: w, height: h, boxes: boxes, ink: ink)
    }

    /// Vision's lines, in the pixels of a `width` × `height` picture, each with its width
    /// in ems (D283). With the picture's `ink`, a lone mark at either end of a line whose
    /// ink runs out of the line's box is a connector read as a character: it's dropped, and
    /// the line takes Vision's box for the rest (D284). One between two words, where a
    /// connector crosses the line, cuts it in two (D483). Each line also notes where its
    /// text's ink runs across it (D285).
    static func read(
        _ image: CGImage, with recogniser: Recogniser, by recognise: @escaping Recognise, width w: Double,
        height h: Double, ink: InkMap? = nil
    ) throws -> [TextBox] {
        let read = try recognise(image, recogniser)
        // Vision's boxes are normalised with the origin at the bottom left.
        func pixels(_ r: CGRect) -> CGRect {
            CGRect(x: r.minX * w, y: (1 - r.maxY) * h, width: r.width * w, height: r.height * h)
        }
        let font = CTFontCreateUIFontForLanguage(.system, 12, nil)
        var lines: [TextBox] = []
        var pieces: [Int: ClosedRange<Double>] = [:]
        for l in read {
            let got = boxes(
                l.text, line: pixels(l.box), confidence: l.confidence, ink: ink, font: font,
                reread: { reread(image, $0, scale: Double(image.width) / w, with: recogniser, by: recognise) }
            ) { l.part($0).map(pixels) }
            for (b, span) in got {
                if let span { pieces[lines.count] = span }
                lines.append(b)
            }
        }
        return dropRepeats(lines, pieces: pieces)
    }

    /// The lines Vision reads in `image`.
    static func vision(_ image: CGImage, _ recogniser: Recogniser) throws -> [Line] {
        let request = textRequest(recogniser)
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        return (request.results ?? []).compactMap { obs in
            guard let best = obs.topCandidates(1).first else { return nil }
            return Line(best.string, confidence: Double(best.confidence), box: obs.boundingBox) {
                (try? best.boundingBox(for: $0))?.boundingBox
            }
        }
    }

    /// The request every read makes. The revision these rules were tuned on (D482): left
    /// unset, Vision takes the newest the SDK knows, so a new Xcode could read the same
    /// picture differently.
    static func textRequest(_ recogniser: Recogniser = .accurate) -> VNRecognizeTextRequest {
        let request = VNRecognizeTextRequest()
        request.revision = VNRecognizeTextRequestRevision3
        request.recognitionLevel = recogniser == .fast ? .fast : .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        return request
    }

    /// The one line Vision reads in `region` (picture pixels; `scale` image pixels to each)
    /// of `image`, with its confidence. Nil when it reads none, or more than one.
    static func reread(
        _ image: CGImage, _ region: CGRect, scale: Double, with recogniser: Recogniser, by recognise: Recognise
    ) -> (String, Double)? {
        let r = CGRect(
            x: region.minX * scale, y: region.minY * scale, width: region.width * scale,
            height: region.height * scale
        ).integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard !r.isEmpty, let crop = image.cropping(to: r) else { return nil }
        guard let read = try? recognise(crop, recogniser), read.count == 1 else { return nil }
        return (read[0].text, read[0].confidence)
    }

    /// One line Vision read, `string` in `line` (image pixels), as text boxes: without a
    /// connector read as a mark at either end (D284), and cut in pieces where one crosses it
    /// (D483), each piece with the span of the line it can take. `at` is Vision's box for
    /// part of the string.
    static func boxes(
        _ string: String, line: CGRect, confidence: Double, ink: InkMap?, font: CTFont?,
        reread: ((CGRect) -> (String, Double)?)? = nil, at: (Range<String.Index>) -> CGRect?
    ) -> [(box: TextBox, span: ClosedRange<Double>?)] {
        var text = string[...]
        func connector(_ mark: Range<String.Index>, rest: Range<String.Index>) -> Bool {
            guard let ink, let m = at(mark) else { return false }
            if ink.runsOut(of: line, from: m) { return true }
            // A fork Vision drew the line's box round (D492): its ink stands half as tall
            // again as the words beside it, which no character in a title does.
            guard let r = at(rest), let words = ink.inkHeight(in: r), let mine = ink.inkHeight(in: m) else {
                return false
            }
            return mine >= 1.5 * words
        }
        // The line's room once a connector's mark is dropped: up to the mark.
        var room = line
        for last in [true, false] {
            if let (mark, rest) = endMark(text, last: last), connector(mark, rest: rest) {
                text = string[rest]
                if let m = at(mark) {
                    if last {
                        room.size.width = max(0, m.minX - room.minX)
                    } else {
                        room = CGRect(x: m.maxX, y: room.minY, width: max(0, room.maxX - m.maxX), height: room.height)
                    }
                }
            }
        }
        let parts = cut(text, line: line, ink: ink, at: at)
        // Vision misreads the words beside a connector it took for a mark ("Morning" and a
        // fork as "Moring <"): read the rest again on its own, up to the mark (D492).
        var clean: Substring?
        if text.count < string.count, parts.count == 1, let reread,
            let kept = at(text.startIndex..<text.endIndex)
        {
            let pad = 0.15 * kept.height
            let x0 = max(room.minX, kept.minX - pad)
            let x1 = min(room.maxX, kept.maxX + pad)
            if x1 > x0, let (again, sure) = reread(CGRect(x: x0, y: line.minY, width: x1 - x0, height: line.height)),
                sure >= confidence, endMark(again[...], last: true) == nil, endMark(again[...], last: false) == nil,
                again.contains { !$0.isWhitespace && !strokeMarks.contains($0) }
            {
                clean = again[...]
            }
        }
        return parts.map { part, span in
            var r = line
            if part.count < string.count, let kept = at(part.startIndex..<part.endIndex) { r = kept }
            let part = clean ?? part
            if parts.count > 1 {
                // Vision can share a cut line's width out by characters, over the connector,
                // or put a piece's box beyond it: the piece keeps to its span, on the line's row.
                let x0 = max(r.minX, span.lowerBound)
                let x1 = min(r.maxX, span.upperBound)
                let (lo, hi) = x1 > x0 ? (x0, x1) : (span.lowerBound, span.upperBound)
                r = CGRect(x: lo, y: line.minY, width: hi - lo, height: line.height)
            }
            var b = TextBox(
                String(part), x: r.minX, y: r.minY, width: r.width, height: r.height, confidence: confidence)
            b.em = font.flatMap { ems(part, in: $0) }
            b.inked = ink.map { $0.inked(r) }.map { $0.minX...$0.maxX }
            return (b, parts.count > 1 ? span : nil)
        }
    }

    /// `text` cut where a connector crosses its `line`: at the lone stroke-like mark between
    /// two words that Vision put nearest each stroke of the picture's ink across the line
    /// (`InkMap.strokes(across:)`). Vision can read two topics on one row, and the connector
    /// between them, as one line ("Two nights - Hotel for the team"). Each piece comes with
    /// the span its box can take, up to the connector. The whole text when there's no cut.
    static func cut(
        _ text: Substring, line: CGRect, ink: InkMap?, at: (Range<String.Index>) -> CGRect?
    ) -> [(text: Substring, span: ClosedRange<Double>)] {
        let whole: [(text: Substring, span: ClosedRange<Double>)] = [(text, line.minX...max(line.minX, line.maxX))]
        let words = text.split(whereSeparator: \.isWhitespace)
        let marks = words.indices.dropFirst().dropLast().filter {
            words[$0].count == 1 && words[$0].first.map(strokeMarks.contains) == true
        }
        guard !marks.isEmpty, let strokes = ink?.strokes(across: line), !strokes.isEmpty else { return whole }
        let centres = marks.compactMap { k in at(words[k].startIndex..<words[k].endIndex).map { (k, $0.midX) } }
        var cuts: [Int: ClosedRange<Double>] = [:]
        for s in strokes {
            // How far a mark's centre is from the stroke; within a line's height counts.
            func off(_ x: Double) -> Double { max(0, s.lowerBound - x, x - s.upperBound) }
            let near = centres.filter { cuts[$0.0] == nil && off($0.1) <= line.height }
            if let (k, _) = near.min(by: { off($0.1) < off($1.1) }) { cuts[k] = s }
        }
        var parts: [(text: Substring, span: ClosedRange<Double>)] = []
        var first = 0
        var left = line.minX
        for (k, s) in cuts.sorted(by: { $0.key < $1.key }) where k > first {
            parts.append((text[words[first].startIndex..<words[k - 1].endIndex], left...max(left, s.lowerBound)))
            first = k + 1
            left = s.upperBound
        }
        guard !parts.isEmpty else { return whole }
        let rest = text[words[first].startIndex..<words[words.count - 1].endIndex]
        parts.append((rest, min(left, line.maxX)...line.maxX))
        return parts
    }

    /// `boxes` without each piece of a cut line (`pieces`, by index, with their spans) that
    /// a whole line already reads: one on the same row, with the piece's text, over half of
    /// the piece's span (or half its own width). Vision on one Mac read "Two nights" on its
    /// own and again with the connector and the topic beside it, as "nights - Hotel for the
    /// team" (D483). The span comes from the line's box and the connector's ink, where
    /// Vision's box for the piece needn't be anywhere near its text.
    static func dropRepeats(_ boxes: [TextBox], pieces: [Int: ClosedRange<Double>]) -> [TextBox] {
        boxes.indices.filter { i in
            guard let span = pieces[i] else { return true }
            return !boxes.indices.contains { j in
                let o = boxes[j]
                guard pieces[j] == nil, o.text.contains(boxes[i].text), o.verticalOverlap(boxes[i]) >= 0.5 else {
                    return false
                }
                let shared = min(o.maxX, span.upperBound) - max(o.minX, span.lowerBound)
                return shared >= 0.5 * min(o.width, span.upperBound - span.lowerBound)
            }
        }.map { boxes[$0] }
    }

    /// What a connector's line, fork or curve can be read as.
    static let strokeMarks: Set<Character> = [
        "-", "–", "—", "_", "~", "=", "|", "/", "\\", "<", ">", "‹", "›", "(", ")", "[", "]", "{", "}",
        // A connector's end dot.
        "•", "·", "∙", "●",
    ]

    /// A lone stroke-like mark set off by a space at the end of `text` (or, with `last`
    /// false, its start): the mark's range and the rest's. Nil when there's none, or
    /// nothing else.
    static func endMark(_ text: Substring, last: Bool) -> (mark: Range<String.Index>, rest: Range<String.Index>)? {
        let words = text.split(whereSeparator: \.isWhitespace)
        guard words.count >= 2 else { return nil }
        let mark = last ? words[words.count - 1] : words[0]
        guard mark.count == 1, let c = mark.first, strokeMarks.contains(c) else { return nil }
        let rest =
            last
            ? words[0].startIndex..<words[words.count - 2].endIndex
            : words[1].startIndex..<words[words.count - 1].endIndex
        return (mark.startIndex..<mark.endIndex, rest)
    }

    /// How wide `text` sets in `font`, per point of its size.
    static func ems(_ text: Substring, in font: CTFont) -> Double? {
        guard
            let s = CFAttributedStringCreate(
                nil, String(text) as CFString, [kCTFontAttributeName as String: font] as CFDictionary)
        else { return nil }
        let line = CTLineCreateWithAttributedString(s)
        let width = CTLineGetTypographicBounds(line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line)
        return width > 0 ? width / CTFontGetSize(font) : nil
    }

    /// The picture at twice its size, smoothly scaled, on white.
    static func doubled(_ image: CGImage) -> CGImage? {
        let w = image.width * 2
        let h = image.height * 2
        guard
            let ctx = CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    /// The pages to read: a PDF's, a TIFF's, or one picture's.
    struct Source {
        var pdf: CGPDFDocument?
        var images: CGImageSource?
        var count: Int
        /// One scale for every PDF page, so text sizes compare across pages.
        var scale: CGFloat = 1

        init(_ data: Data, name: String) throws {
            if data.starts(with: Array("%PDF".utf8)) {
                guard let provider = CGDataProvider(data: data as CFData), let pdf = CGPDFDocument(provider),
                    pdf.numberOfPages > 0
                else { throw ImportError.invalid(name, "not a readable PDF") }
                if pdf.isEncrypted && !pdf.isUnlocked { throw ImportError.encrypted(name) }
                self.pdf = pdf
                count = pdf.numberOfPages
                let longest =
                    (1...min(count, ImageText.maxPages)).compactMap { pdf.page(at: $0) }
                    .map { $0.getBoxRect(.cropBox) }.map { max($0.width, $0.height) }.max() ?? 1
                scale = pdfSide / max(longest, 1)
                return
            }
            guard let src = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(src) > 0
            else { throw ImportError.invalid(name, "not a readable image") }
            images = src
            // A TIFF's images are pages; a GIF's are animation frames, read as one picture.
            let type = CGImageSourceGetType(src).map { $0 as String }
            count = type.flatMap { UTType($0) }?.conforms(to: .tiff) == true ? CGImageSourceGetCount(src) : 1
        }

        func image(_ i: Int, name: String) throws -> CGImage {
            if let images {
                guard
                    let image = CGImageSourceCreateImageAtIndex(
                        images, i, [kCGImageSourceShouldAllowFloat: false] as CFDictionary)
                else { throw ImportError.invalid(name, "not a readable image") }
                return image
            }
            guard let pdf, let page = pdf.page(at: i + 1) else { throw ImportError.invalid(name, "not a readable PDF") }
            let box = page.getBoxRect(.cropBox)
            let size = CGSize(
                width: max(1, (box.width * scale).rounded()), height: max(1, (box.height * scale).rounded()))
            guard
                let ctx = CGContext(
                    data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { throw ImportError.invalid(name, "couldn’t render the PDF page") }
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.fill(CGRect(origin: .zero, size: size))
            ctx.scaleBy(x: scale, y: scale)
            ctx.translateBy(x: -box.minX, y: -box.minY)
            ctx.drawPDFPage(page)
            guard let image = ctx.makeImage() else { throw ImportError.invalid(name, "couldn’t render the PDF page") }
            return image
        }
    }
}

extension ImageOutline {
    /// Reads an image or every page of a PDF and rebuilds the structure with the layout
    /// heuristics alone. `page` and `recognise` stand in for Vision, as in
    /// `ImageText.recognize`.
    public static func read(
        _ data: Data, name: String, progress: (@Sendable (Int, Int) -> Void)? = nil,
        page: (@Sendable (CGImage, Int) throws -> RecognisedImage)? = nil, recognise: ImageText.Recognise? = nil
    ) throws -> ImageImport {
        let pages = try ImageText.recognize(data, name: name, progress: progress, page: page, recognise: recognise)
        let base = ((name as NSString).lastPathComponent as NSString).deletingPathExtension
        let result = build(pages: pages, title: base)
        guard result.outlines.contains(where: { !$0.units.isEmpty }) else {
            // The accurate recogniser failed and the fast one saw nothing: there may be text.
            if result.fast > 0 { throw ImageText.failed(name) }
            throw ImportError.invalid(name, "no text found in the image")
        }
        return result
    }
}
