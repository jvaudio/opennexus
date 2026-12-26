import CoreGraphics
import Foundation
import ImageIO
import NexusCore
import NexusScene
import NexusTheme
import UniformTypeIdentifiers

/// Visual exports (artboards 30 and 51): PNG, JPEG, PDF (single page or tiled for print)
/// and the scope helpers. Everything renders offscreen through the same layers as the
/// canvas, so exports look exactly like the map. No watermark, ever.
@MainActor
public enum ImageExporter {
    public enum Scope: String, CaseIterable, Sendable {
        /// `zone`: one zone and its contents (D155); offered only when exporting a zone.
        case canvas, selection, branch, zone
        public var title: String { rawValue.capitalized }
    }

    public enum Background: String, CaseIterable, Sendable {
        case theme, white, transparent
        public var title: String { rawValue.capitalized }
    }

    public struct Options: Equatable, Sendable {
        public var scope: Scope = .canvas
        /// Topics for selection scope; the branch top for branch scope.
        public var selection: [NodeID] = []
        /// The zone for zone scope.
        public var zone: String?
        public var scale: Double = 2
        public var background: Background = .theme
        public var padding: Double = 48
        /// Render with another theme (nil keeps the canvas theme).
        public var theme: String?
        /// Settings › Export › Image frame: none, softShadow, window, gradientMat, paper, darkMat.
        public var frame = "none"
        /// fit, 1:1, 4:3, 16:9 or 9:16: the framed image is padded out to this ratio.
        public var aspect = "fit"
        public var mat = RGBA(hex: "#C9C5FA")
        public var displayP3 = false
        /// Formulas drawn into the picture; a PDF leaves them out and draws them over it as
        /// paths (M48).
        public var formulas = true
        public init() {}

        /// The colour behind what hides a line (a title, a hollow cap): the background that is drawn, and
        /// on a transparent one, where there is none, the canvas's.
        func backdrop(canvas: RGBA) -> RGBA { background == .white ? RGBA(r: 1, g: 1, b: 1, a: 1) : canvas }
    }

    /// Largest bitmap edge (Core Graphics and most viewers cope; beyond this, use PDF or SVG).
    public static let maxPixels = 16_384

    /// The topics a scope draws (nil: everything).
    public static func keep(_ c: Canvas, _ o: Options) -> Set<NodeID>? {
        switch o.scope {
        case .canvas: return nil
        case .branch:
            guard let top = o.selection.first, c.nodes[top] != nil else { return nil }
            return Set(c.subtree(top))
        case .selection:
            let ids = o.selection.filter { c.nodes[$0] != nil }
            return ids.isEmpty ? nil : Set(ids)
        case .zone:
            guard let z = c.zones.first(where: { $0.id == o.zone }) else { return nil }
            return Set(z.members.flatMap { c.subtree($0) })
        }
    }

    /// The zone a zone-scoped export keeps, frame and all, even when it holds nothing.
    static func keptZone(_ c: Canvas, _ o: Options) -> String? {
        o.scope == .zone && c.zones.contains { $0.id == o.zone } ? o.zone : nil
    }

    /// An offscreen controller showing `canvas` with the export's scope and theme. Exports
    /// wait for every formula (M48).
    static func controller(_ model: DocumentModel, canvas id: CanvasID, _ o: Options) -> CanvasController {
        MathEngine.waiting { makeController(model, canvas: id, o) }
    }

    private static func makeController(_ model: DocumentModel, canvas id: CanvasID, _ o: Options) -> CanvasController {
        var m = model
        if let t = o.theme { m.canvases[id]?.style.theme = t }
        let controller = CanvasController(store: DocumentStore(model: m))
        controller.rendersThemeAsNamed = true
        controller.switchCanvas(to: id)
        controller.isolate = keep(controller.canvas, o)
        controller.isolateZone = keptZone(controller.canvas, o)
        controller.rebuildScene()
        return controller
    }

    /// The content rectangle (world points) including padding.
    public static func contentRect(_ model: DocumentModel, canvas id: CanvasID, _ o: Options) -> CGRect {
        let b = controller(model, canvas: id, o).scene.bounds
        return b.isNull
            ? CGRect(x: 0, y: 0, width: 200, height: 120) : b.insetBy(dx: -o.padding, dy: -o.padding).integral
    }

    /// Pixel size an export will have.
    public static func pixelSize(_ model: DocumentModel, canvas id: CanvasID, _ o: Options) -> CGSize {
        let r = contentRect(model, canvas: id, o)
        let k = effectiveScale(r, o.scale)
        return CGSize(width: (r.width * k).rounded(), height: (r.height * k).rounded())
    }

    static func effectiveScale(_ r: CGRect, _ scale: Double) -> CGFloat {
        let s = CGFloat(min(max(scale, 0.1), 8))
        return min(s, CGFloat(maxPixels) / max(r.width, r.height, 1))
    }

    /// Renders the export as a bitmap. `crop` (world points) overrides the content rect,
    /// as Map Shot does.
    public static func image(_ model: DocumentModel, canvas id: CanvasID, _ o: Options, crop: CGRect? = nil) -> CGImage?
    {
        MathEngine.waiting { render(model, canvas: id, o, crop: crop) }
    }

    private static func render(_ model: DocumentModel, canvas id: CanvasID, _ o: Options, crop: CGRect?) -> CGImage? {
        let hid = MathLayout.hidesFormulas
        MathLayout.hidesFormulas = !o.formulas
        defer { MathLayout.hidesFormulas = hid }
        let controller = controller(model, canvas: id, o)
        let b = controller.scene.bounds
        let rect =
            crop
            ?? (b.isNull
                ? CGRect(x: 0, y: 0, width: 200, height: 120) : b.insetBy(dx: -o.padding, dy: -o.padding).integral)
        let k = effectiveScale(rect, o.scale)
        let size = CGSize(width: (rect.width * k).rounded(), height: (rect.height * k).rounded())
        guard size.width >= 1, size.height >= 1 else { return nil }
        // The layers are laid out at zoom k, so text rasterises at the export's resolution.
        let backdrop = o.backdrop(canvas: controller.scene.canvasColor)
        let renderer = renderer(controller, size: size, backdrop: backdrop)
        renderer.place(Camera(offset: CGPoint(x: -rect.minX * k, y: -rect.minY * k), zoom: k))
        let bg: RGBA? =
            switch o.background {
            case .theme, .white: backdrop
            case .transparent: nil
            }
        let img = draw(renderer, size: size, background: bg, displayP3: o.displayP3)
        guard let img, crop == nil, o.frame != "none" || o.aspect != "fit" else { return img }
        return framed(img, o, scale: k, canvas: controller.scene.canvasColor)
    }

    /// The export's formulas, each with its baseline's left end in world points (M48).
    static func formulas(_ model: DocumentModel, canvas id: CanvasID, _ o: Options) -> [MathLayout.Placed] {
        MathEngine.waiting {
            let scene = controller(model, canvas: id, o).scene
            return scene.order.flatMap {
                scene.nodes[$0]?.formulas(theme: scene.theme, canvas: scene.canvasColor) ?? []
            }
        }
    }

    /// Formulas as paths over a PDF's picture of the world rect `rect`, drawn `scale` times
    /// its size with its top-left corner at `topLeft` (PDF space, y up).
    static func drawFormulas(
        _ formulas: [MathLayout.Placed], in ctx: CGContext, from rect: CGRect, scale: CGFloat, topLeft: CGPoint
    ) {
        for f in formulas {
            let at = CGPoint(
                x: topLeft.x + (f.origin.x - rect.minX) * scale, y: topLeft.y - (f.origin.y - rect.minY) * scale)
            f.run.glyphs.draw(
                in: ctx, at: at, fontSize: f.run.fontSize * scale,
                color: f.color?.cgColor ?? CGColor(gray: 0, alpha: 1), flipped: false)
        }
    }

    /// The six image frames of Settings › Export (artboard 39), padded to the aspect ratio.
    static func framed(_ img: CGImage, _ o: Options, scale k: CGFloat, canvas: RGBA) -> CGImage? {
        let w = CGFloat(img.width)
        let h = CGFloat(img.height)
        let (out, card, bar) = frameGeometry(CGSize(width: w, height: h), o, scale: k)
        let outW = out.width
        let outH = out.height
        let space = CGColorSpace(name: o.displayP3 ? CGColorSpace.displayP3 : CGColorSpace.sRGB)!
        guard
            let ctx = CGContext(
                data: nil, width: Int(outW.rounded()), height: Int(outH.rounded()), bitsPerComponent: 8, bytesPerRow: 0,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)
        else { return img }
        let full = CGRect(x: 0, y: 0, width: outW, height: outH)
        switch o.frame {
        case "gradientMat":
            let colors = [o.mat.cgColor, RGBA(hex: "#BFE7E3").cgColor] as CFArray
            if let g = CGGradient(colorsSpace: space, colors: colors, locations: [0, 1]) {
                ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: outH), end: CGPoint(x: outW, y: 0), options: [])
            }
        case "paper":
            ctx.setFillColor(RGBA(hex: "#F4EFE4").cgColor)
            ctx.fill(full)
        case "darkMat":
            ctx.setFillColor(RGBA(hex: "#1D1D22").cgColor)
            ctx.fill(full)
        case "none":
            ctx.setFillColor(canvas.cgColor)
            ctx.fill(full)
        default: break  // soft shadow and window sit on transparency
        }
        let radius: CGFloat = o.frame == "none" ? 0 : 12 * k
        if o.frame != "none" && o.frame != "paper" {
            ctx.saveGState()
            ctx.setShadow(
                offset: CGSize(width: 0, height: -8 * k), blur: 28 * k,
                color: CGColor(gray: 0, alpha: o.frame == "darkMat" ? 0.5 : 0.22))
            ctx.setFillColor(canvas.cgColor)
            ctx.addPath(CGPath(roundedRect: card, cornerWidth: radius, cornerHeight: radius, transform: nil))
            ctx.fillPath()
            ctx.restoreGState()
        }
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: card, cornerWidth: radius, cornerHeight: radius, transform: nil))
        ctx.clip()
        ctx.draw(img, in: CGRect(x: card.minX, y: card.minY, width: w, height: h))
        if bar > 0 {
            let top = CGRect(x: card.minX, y: card.maxY - bar, width: w, height: bar)
            ctx.setFillColor(RGBA(hex: "#ECECEE").cgColor)
            ctx.fill(top)
            for (i, c) in ["#FF5F57", "#FEBC2E", "#28C840"].enumerated() {
                let d = 12 * k
                ctx.setFillColor(RGBA(hex: c).cgColor)
                ctx.fillEllipse(
                    in: CGRect(x: top.minX + 12 * k + CGFloat(i) * 20 * k, y: top.midY - d / 2, width: d, height: d))
            }
        }
        ctx.restoreGState()
        return ctx.makeImage()
    }

    /// A framed image's size, and the card holding the picture (`size`, pixels) and the
    /// window's bar above it, from the bottom-left corner (y up).
    static func frameGeometry(_ size: CGSize, _ o: Options, scale k: CGFloat) -> (CGSize, CGRect, CGFloat) {
        let w = size.width
        let h = size.height
        let pad: CGFloat = o.frame == "none" ? 0 : 48 * k
        let bar: CGFloat = o.frame == "window" ? 28 * k : 0
        var outW = w + pad * 2
        var outH = h + bar + pad * 2
        let ratios: [String: CGFloat] = ["1:1": 1, "4:3": 4 / 3, "16:9": 16 / 9, "9:16": 9 / 16]
        if let r = ratios[o.aspect] {
            if outW / outH > r { outH = outW / r } else { outW = outH * r }
        }
        let card = CGRect(x: (outW - w) / 2, y: (outH - h - bar) / 2, width: w, height: h + bar)
        return (CGSize(width: outW, height: outH), card, bar)
    }

    /// A canvas as a PDF page's picture (Export › PDF › All canvases): the image, framed
    /// as the export's options say, without its formulas, which `pdfPages` draws over it
    /// as paths (M48).
    struct PDFPicture {
        var image: CGImage
        var formulas: [MathLayout.Placed]
        /// The content's world rect, its pixels per point, and its top-left corner in the
        /// image (pixels, y up).
        var rect: CGRect
        var scale: CGFloat
        var topLeft: CGPoint
    }

    static func pdfPicture(_ model: DocumentModel, canvas id: CanvasID, _ o: Options) -> PDFPicture? {
        var o = o
        o.formulas = false
        guard let img = image(model, canvas: id, o) else { return nil }
        let rect = contentRect(model, canvas: id, o)
        let k = effectiveScale(rect, o.scale)
        let content = CGSize(width: (rect.width * k).rounded(), height: (rect.height * k).rounded())
        let card =
            o.frame == "none" && o.aspect == "fit"
            ? CGRect(origin: .zero, size: content) : frameGeometry(content, o, scale: k).1
        return PDFPicture(
            image: img, formulas: formulas(model, canvas: id, o), rect: rect, scale: k,
            topLeft: CGPoint(x: card.minX, y: card.minY + content.height))
    }

    /// A renderer showing the controller's scene in a view of `size`, as an export draws
    /// it: final frames, no selection ring or grid, Reduce Motion. One pixel per point,
    /// so text rasterises at the export's own scale, whatever the display.
    static func renderer(_ controller: CanvasController, size: CGSize, backdrop: RGBA? = nil) -> SceneRenderer {
        let renderer = SceneRenderer()
        renderer.backingScale = 1
        renderer.exportMode = true
        renderer.elements.backdrop = backdrop
        renderer.viewSize = size
        renderer.asset = { [weak controller] in controller?.store.model.assets[$0] }
        renderer.update(controller.scene, state: controller.renderState(reduceMotion: true), animated: false)
        return renderer
    }

    static func draw(_ renderer: SceneRenderer, size: CGSize, background: RGBA?, displayP3: Bool = false) -> CGImage? {
        guard
            let ctx = CGContext(
                data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: displayP3 ? CGColorSpace.displayP3 : CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)
        else { return nil }
        renderer.render(in: ctx, background: background)
        return ctx.makeImage()
    }

    // MARK: Encoders

    nonisolated public static func png(_ img: CGImage) -> Data {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            return Data()
        }
        CGImageDestinationAddImage(dest, img, nil)
        CGImageDestinationFinalize(dest)
        return data as Data
    }

    /// A pasted or dropped bitmap (PNG, TIFF, HEIC…) as PNG, with its size in pixels.
    nonisolated public static func png(fromImage data: Data) -> (Data, CGSize)? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
            let img = CGImageSourceCreateImageAtIndex(src, 0, nil)
        else { return nil }
        return (png(img), CGSize(width: img.width, height: img.height))
    }

    /// JPEG has no alpha: transparent areas become `matte`.
    public static func jpeg(_ img: CGImage, quality: Double, matte: RGBA = RGBA(r: 1, g: 1, b: 1, a: 1)) -> Data {
        let w = img.width
        let h = img.height
        guard
            let ctx = CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue)
        else { return Data() }
        ctx.setFillColor(matte.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let flat = ctx.makeImage() else { return Data() }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            return Data()
        }
        CGImageDestinationAddImage(
            dest, flat, [kCGImageDestinationLossyCompressionQuality: min(max(quality, 0.05), 1)] as CFDictionary)
        CGImageDestinationFinalize(dest)
        return data as Data
    }

    // MARK: Split by main branch (artboard 51)

    /// One PNG per first-level branch, named `01-positioning.png`, with the same options.
    public static func splitByBranch(_ model: DocumentModel, canvas id: CanvasID, _ o: Options) -> [(
        name: String, png: Data
    )] {
        guard let c = model.canvases[id] else { return [] }
        var out: [(String, Data)] = []
        for (i, b) in (c.nodes[c.root]?.children ?? []).enumerated() {
            var bo = o
            bo.scope = .branch
            bo.selection = [b]
            guard let img = image(model, canvas: id, bo) else { continue }
            out.append((String(format: "%02d-%@.png", i + 1, slug(c.nodes[b]?.text ?? "branch")), png(img)))
        }
        return out
    }

    /// File names from titles (D195): no path separators, colons or control characters,
    /// no leading dots, at most 100 characters, `fallback` when nothing is left, and
    /// unique ignoring case ("Ideas", "Ideas 2").
    public static func fileNames(_ titles: [String], fallback: String) -> [String] {
        var used = Set<String>()
        return titles.map { t in
            let cleaned = String(
                t.unicodeScalars.map { s -> Character in
                    s.properties.generalCategory == .control || "/\\:".unicodeScalars.contains(s) ? "-" : Character(s)
                })
            var base = String(cleaned.trimmingCharacters(in: .whitespacesAndNewlines).drop { $0 == "." }.prefix(100))
            base = base.trimmingCharacters(in: .whitespaces)
            if base.isEmpty { base = fallback }
            var name = base
            var i = 2
            while used.contains(name.lowercased()) {
                name = "\(base) \(i)"
                i += 1
            }
            used.insert(name.lowercased())
            return name
        }
    }

    public static func slug(_ s: String) -> String {
        let folded = s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current).lowercased()
        let parts = folded.split { !$0.isLetter && !$0.isNumber }
        let joined = parts.joined(separator: "-")
        return joined.isEmpty ? "branch" : String(joined.prefix(48))
    }
}

// MARK: PDF and print (artboard 50)

@MainActor
public enum PrintLayout {
    public enum Content: String, CaseIterable, Sendable {
        /// `zone` is offered only when printing a zone (D155).
        case canvas, branch, outline, zone
        public var title: String { rawValue.capitalized }
    }

    public enum Paper: String, CaseIterable, Sendable {
        case a4 = "A4", letter = "Letter", a3 = "A3", legal = "Legal"
        public var size: CGSize {
            switch self {
            case .a4: CGSize(width: 595, height: 842)
            case .letter: CGSize(width: 612, height: 792)
            case .a3: CGSize(width: 842, height: 1191)
            case .legal: CGSize(width: 612, height: 1008)
            }
        }
    }

    public struct Options: Equatable, Sendable {
        public var content: Content = .canvas
        public var branch: NodeID?
        /// The zone for zone content.
        public var zone: String?
        public var paper: Paper = .a4
        public var landscape = true
        /// Fit the map on one page, or print at actual size.
        public var fitPage = false
        public var tile = true
        public var background = false
        public var notesAppendix = true
        public var header = true
        /// Formulas in topics and notes typeset (Settings › Editing › Typeset math in text).
        public var typesetMath = true
        public var title = ""
        public var date = Date()
        public init() {}

        public var pageSize: CGSize {
            let s = paper.size
            return landscape ? CGSize(width: s.height, height: s.width) : s
        }
    }

    /// Print text is always dark on paper: the light appearance's label colours.
    static let ink = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 216.0 / 255)
    static let inkSecondary = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 127.0 / 255)
    static let margin: CGFloat = 36
    static let headerHeight: CGFloat = 22

    static func printable(_ o: Options) -> CGRect {
        let p = o.pageSize
        let top = margin + (o.header ? headerHeight : 0)
        return CGRect(x: margin, y: margin, width: p.width - margin * 2, height: p.height - margin - top)
    }

    /// Pages across × down for the map at actual size.
    public static func grid(content: CGSize, _ o: Options) -> (cols: Int, rows: Int) {
        if o.fitPage || !o.tile { return (1, 1) }
        let r = printable(o)
        return (
            max(1, Int((content.width / r.width).rounded(.up))), max(1, Int((content.height / r.height).rounded(.up)))
        )
    }

    /// The print document as PDF: map pages (fit, single or tiled with cut marks), an
    /// outline for Outline content, and the notes appendix.
    public static func pdf(_ model: DocumentModel, canvas id: CanvasID, _ o: Options) -> (data: Data, pages: Int) {
        MathEngine.waiting { make(model, canvas: id, o) }
    }

    private static func make(_ model: DocumentModel, canvas id: CanvasID, _ o: Options) -> (data: Data, pages: Int) {
        guard let canvas = model.canvases[id] else { return (Data(), 0) }
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: o.pageSize)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
            let ctx = CGContext(consumer: consumer, mediaBox: &box, nil)
        else { return (Data(), 0) }
        var pages = 0
        let zone = o.content == .zone ? canvas.zones.first { $0.id == o.zone } : nil
        var title =
            o.title.isEmpty ? (canvas.title.isEmpty ? canvas.nodes[canvas.root]?.text ?? "" : canvas.title) : o.title
        if let zone, o.title.isEmpty, !zone.title.isEmpty { title += " – " + zone.title }
        let dateText = o.date.formatted(date: .abbreviated, time: .omitted)

        func begin(_ n: Int, of total: Int) {
            ctx.beginPDFPage(nil)
            pages += 1
            if o.header {
                text(
                    "\(title) · \(dateText)", at: CGPoint(x: margin, y: o.pageSize.height - margin - 12), size: 9,
                    color: inkSecondary)
                if total > 1 {
                    text(
                        "\(n) / \(total)",
                        at: CGPoint(x: o.pageSize.width - margin - 40, y: o.pageSize.height - margin - 12), size: 9,
                        color: inkSecondary)
                }
            }
        }
        func text(_ s: String, at p: CGPoint, size: CGFloat, color: CGColor, bold: Bool = false, width: CGFloat? = nil)
        {
            let a = TextAttributes(font: Fonts.system(size, bold ? .semibold : .regular), color: .fixed(color))
            let attr = o.typesetMath ? MathText.styled(s, a) : StyledText(s, a)
            if let width {
                // Unflipped, wrapped text hangs from the rect's top, so the rect is its height.
                let h = ceil(
                    attr.boundingRect(size: CGSize(width: width, height: 10_000), options: [.lineFragmentOrigin]).height
                )
                attr.draw(
                    with: CGRect(x: p.x, y: p.y, width: width, height: h), options: [.lineFragmentOrigin], in: ctx,
                    flipped: false)
            } else {
                attr.draw(at: p, in: ctx, flipped: false)
            }
        }

        if o.content == .outline {
            var lines: [(String, Int, String?)] = []
            canvas.walk { _, n, d in
                let math = n.textFormat == "math" && o.typesetMath
                lines.append(
                    (math ? "$$\(n.text.trimmingCharacters(in: .whitespacesAndNewlines))$$" : n.text, d, n.note?.text))
            }
            outlinePages(lines, title: title, begin: begin, text: text, o: o, ctx: ctx)
        } else {
            var io = ImageExporter.Options()
            io.padding = 12
            io.background = o.background ? .theme : .transparent
            if o.content == .branch, let b = o.branch {
                io.scope = .branch
                io.selection = [b]
            } else if let zone {
                io.scope = .zone
                io.zone = zone.id
            }
            let rect = ImageExporter.contentRect(model, canvas: id, io)
            let area = printable(o)
            // Rasterise at 3× of print size (300 dpi equivalent at actual size).
            let fit = min(area.width / rect.width, area.height / rect.height, 1)
            let printScale = o.fitPage || !o.tile ? fit : 1
            io.scale = Double(printScale * 3)
            io.formulas = false
            guard let img = ImageExporter.image(model, canvas: id, io) else { return (Data(), 0) }
            let formulas = ImageExporter.formulas(model, canvas: id, io)
            let drawn = CGSize(width: rect.width * printScale, height: rect.height * printScale)
            let (cols, rows) = grid(content: drawn, o)
            let total = cols * rows
            for r in 0..<rows {
                for c in 0..<cols {
                    begin(r * cols + c + 1, of: total)
                    ctx.saveGState()
                    ctx.clip(to: area)
                    // Tile (c, r) shows the slice starting at (c·w, r·h) of the map, top first.
                    let x = area.minX - CGFloat(c) * area.width + (total == 1 ? (area.width - drawn.width) / 2 : 0)
                    let yTop =
                        area.maxY + CGFloat(r) * area.height - (total == 1 ? (area.height - drawn.height) / 2 : 0)
                    ctx.interpolationQuality = .high
                    ctx.draw(img, in: CGRect(x: x, y: yTop - drawn.height, width: drawn.width, height: drawn.height))
                    ImageExporter.drawFormulas(
                        formulas, in: ctx, from: rect, scale: printScale, topLeft: CGPoint(x: x, y: yTop))
                    ctx.restoreGState()
                    if total > 1 { cutMarks(ctx, area) }
                    ctx.endPDFPage()
                }
            }
        }
        if o.notesAppendix {
            var notes: [(String, String)] = []
            let parents = canvas.parentMap()
            // A zone's appendix holds only the notes of its own topics.
            let tops = zone.map(\.members) ?? [canvas.root]
            for top in tops where canvas.nodes[top] != nil {
                canvas.walk(from: top) { id, n, _ in
                    guard let t = n.note?.text, !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        return
                    }
                    let path = (canvas.path(to: id, parents: parents).compactMap { canvas.nodes[$0]?.text } + [n.text])
                        .joined(separator: " › ")
                    notes.append((path, t))
                }
            }
            if !notes.isEmpty { appendix(notes, begin: begin, text: text, o: o, ctx: ctx) }
        }
        ctx.closePDF()
        return (data as Data, pages)
    }

    static func cutMarks(_ ctx: CGContext, _ r: CGRect) {
        ctx.saveGState()
        ctx.setStrokeColor(CGColor.calibratedWhite(0.5))
        ctx.setLineWidth(0.5)
        let l: CGFloat = 10
        for (x, y) in [(r.minX, r.minY), (r.maxX, r.minY), (r.minX, r.maxY), (r.maxX, r.maxY)] {
            let dx: CGFloat = x == r.minX ? -1 : 1
            let dy: CGFloat = y == r.minY ? -1 : 1
            ctx.move(to: CGPoint(x: x + dx * 3, y: y))
            ctx.addLine(to: CGPoint(x: x + dx * (3 + l), y: y))
            ctx.move(to: CGPoint(x: x, y: y + dy * 3))
            ctx.addLine(to: CGPoint(x: x, y: y + dy * (3 + l)))
        }
        ctx.strokePath()
        ctx.restoreGState()
    }

    static func outlinePages(
        _ lines: [(String, Int, String?)], title: String, begin: (Int, Int) -> Void,
        text: (String, CGPoint, CGFloat, CGColor, Bool, CGFloat?) -> Void, o: Options, ctx: CGContext
    ) {
        let area = printable(o)
        var y = area.maxY
        var page = 1
        begin(page, 0)
        for (t, d, note) in lines {
            let size: CGFloat = d == 0 ? 18 : d == 1 ? 13 : 11
            let need = size + 8 + (note == nil ? 0 : 14)
            if y - need < area.minY {
                ctx.endPDFPage()
                page += 1
                begin(page, 0)
                y = area.maxY
            }
            y -= size + 6
            text(t, CGPoint(x: area.minX + CGFloat(d) * 16, y: y), size, ink, d <= 1, nil)
            if let note, !note.isEmpty {
                y -= 13
                text(
                    note.replacingOccurrences(of: "\n", with: " "), CGPoint(x: area.minX + CGFloat(d) * 16 + 8, y: y),
                    9, inkSecondary, false, nil)
            }
        }
        ctx.endPDFPage()
    }

    static func appendix(
        _ notes: [(String, String)], begin: (Int, Int) -> Void,
        text: (String, CGPoint, CGFloat, CGColor, Bool, CGFloat?) -> Void, o: Options, ctx: CGContext
    ) {
        let area = printable(o)
        begin(0, 0)
        var y = area.maxY - 20
        text("Notes", CGPoint(x: area.minX, y: y), 16, ink, true, nil)
        y -= 12
        for (path, note) in notes {
            let a = TextAttributes(font: Fonts.system(10))
            let body = o.typesetMath ? MathText.styled(note, a) : StyledText(note, a)
            let h = body.boundingRect(size: CGSize(width: area.width, height: 10_000), options: [.lineFragmentOrigin])
                .height
            if y - h - 30 < area.minY {
                ctx.endPDFPage()
                begin(0, 0)
                y = area.maxY
            }
            y -= 16
            text(path, CGPoint(x: area.minX, y: y), 10, ink, true, nil)
            y -= h + 4
            text(note, CGPoint(x: area.minX, y: y), 10, inkSecondary, false, area.width)
            y -= 8
        }
        ctx.endPDFPage()
    }

    /// A single-page vector-framed PDF of the export (Export sheet › PDF).
    public static func singlePage(
        _ model: DocumentModel, canvas id: CanvasID, _ io: ImageExporter.Options, links: Bool = true
    ) -> Data {
        pages(model, canvas: id, [io], links: links)
    }

    /// One page per set of options, each its content's size: a zone per page (D195).
    public static func pages(
        _ model: DocumentModel, canvas id: CanvasID, _ pages: [ImageExporter.Options], links: Bool = true
    ) -> Data {
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
            let ctx = CGContext(consumer: consumer, mediaBox: nil, nil)
        else { return Data() }
        for io in pages { page(ctx, model, canvas: id, io, links: links) }
        ctx.closePDF()
        return data as Data
    }

    private static func page(
        _ ctx: CGContext, _ model: DocumentModel, canvas id: CanvasID, _ io: ImageExporter.Options, links: Bool
    ) {
        var io = io
        io.frame = "none"
        io.aspect = "fit"
        let rect = ImageExporter.contentRect(model, canvas: id, io)
        var x = io
        x.scale = max(io.scale, 2)
        x.formulas = false
        guard let img = ImageExporter.image(model, canvas: id, x) else { return }
        var box = CGRect(origin: .zero, size: rect.size)
        ctx.beginPDFPage(
            [kCGPDFContextMediaBox as String: Data(bytes: &box, count: MemoryLayout<CGRect>.size)] as CFDictionary)
        ctx.draw(img, in: box)
        ImageExporter.drawFormulas(
            ImageExporter.formulas(model, canvas: id, x), in: ctx, from: rect, scale: 1,
            topLeft: CGPoint(x: 0, y: rect.height))
        // Settings › Export › Clickable topic links: web links become link annotations.
        if links {
            let scene = ImageExporter.controller(model, canvas: id, io).scene
            let c = model.canvases[id]
            for (nid, n) in scene.nodes {
                guard let link = c?.nodes[nid]?.link, link.hasPrefix("http"), let url = URL(string: link) else {
                    continue
                }
                let r = n.frame.rect
                let pdf = CGRect(x: r.minX - rect.minX, y: rect.maxY - r.maxY, width: r.width, height: r.height)
                ctx.setURL(url as CFURL, for: pdf)
            }
        }
        ctx.endPDFPage()
    }
}
