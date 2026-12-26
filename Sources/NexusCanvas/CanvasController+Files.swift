import CoreGraphics
import Foundation
import NexusAI
import NexusCore
import NexusFormat
import NexusInterchange
import NexusKeys
import NexusScene
import NexusTheme
import UniformTypeIdentifiers

// MARK: Export formats (artboard 30)

public enum ExportFormat: String, CaseIterable, Sendable, Identifiable {
    case png, jpeg, svg, pdf
    case mermaid, plantuml, drawio, json, opml, xmind
    case markdown, word, powerpoint, keynote, csv, excel, html
    case ganttPNG, ganttJPEG, ganttPDF, tasksCSV, ics

    public var id: String { rawValue }

    public enum Group: String, CaseIterable, Sendable {
        case visual = "VISUAL", structural = "STRUCTURAL", document = "DOCUMENT", tasks = "TASKS"
    }

    public var group: Group {
        switch self {
        case .png, .jpeg, .svg, .pdf: .visual
        case .mermaid, .plantuml, .drawio, .json, .opml, .xmind: .structural
        case .ganttPNG, .ganttJPEG, .ganttPDF, .tasksCSV, .ics: .tasks
        default: .document
        }
    }

    public var title: String {
        switch self {
        case .png: "PNG"
        case .jpeg: "JPEG"
        case .svg: "SVG"
        case .pdf: "PDF"
        case .mermaid: Loc.t("Mermaid")
        case .plantuml: "PlantUML"
        case .drawio: "draw.io"
        case .json: Loc.t("JSON · YAML")
        case .opml: "OPML"
        case .xmind: "Xmind"
        case .markdown: Loc.t("Markdown")
        case .word: Loc.t("Word")
        case .powerpoint: "PowerPoint"
        case .keynote: Loc.t("Keynote")
        case .csv: Loc.t("CSV · threats")
        case .excel: "Excel"
        case .html: Loc.t("Interactive HTML")
        case .ganttPNG: Loc.t("Gantt · PNG")
        case .ganttJPEG: Loc.t("Gantt · JPEG")
        case .ganttPDF: Loc.t("Gantt · PDF")
        case .tasksCSV: Loc.t("Tasks · CSV")
        case .ics: Loc.t("Calendar")
        }
    }

    public var ext: String {
        switch self {
        case .png: "png"
        case .jpeg: "jpg"
        case .svg: "svg"
        case .pdf: "pdf"
        case .mermaid: "mmd"
        case .plantuml: "puml"
        case .drawio: "drawio"
        case .json: "json"
        case .opml: "opml"
        case .xmind: "xmind"
        case .markdown: "md"
        case .word: "docx"
        case .powerpoint: "pptx"
        case .keynote: "key"
        case .csv: "csv"
        case .excel: "xlsx"
        case .html: "html"
        case .ganttPNG: "png"
        case .ganttJPEG: "jpg"
        case .ganttPDF: "pdf"
        case .tasksCSV: "csv"
        case .ics: "ics"
        }
    }

    /// The written file's extension (Keynote opens the .pptx; D74).
    public var fileExt: String { self == .keynote ? "pptx" : self == .json ? "json" : ext }

    public var isText: Bool {
        [.svg, .mermaid, .plantuml, .drawio, .json, .opml, .markdown, .csv, .tasksCSV, .ics].contains(self)
    }
    /// The Gantt as an image or PDF (M11).
    public var isGantt: Bool { [.ganttPNG, .ganttJPEG, .ganttPDF].contains(self) }
    public var isVisual: Bool { group == .visual }
}

/// The export sheet's settings; the last ones are remembered per format.
public struct ExportState: Equatable, Sendable {
    public var format: ExportFormat = .png
    public var image = ImageExporter.Options()
    public var jpegQuality = 0.85
    public var svg = SVGExporter.Options()
    public var mermaid: MermaidFormat.Flavour?
    public var markdown = MarkdownFormat.Options()
    public var yaml = false
    public var prettyJSON = true
    /// PDF: this canvas, every canvas, or the presentation.
    public var pdfScope = "canvas"
    /// Mask emails, keys and names in the exported copy (Settings › Export › Data masking).
    public var mask = false
    /// Show the masking toggle in the sheet (Data masking: Ask).
    public var askMask = false
    /// Settings › Export › Split by main branch (PNG and JPEG).
    public var split = false
    /// The Gantt's image and PDF options (M11).
    public var gantt = GanttExporter.Options()
    /// Xmind: write XMind 8's `content.xml` instead of Xmind 2020's `content.json` (M18).
    public var xmind8 = false
    /// Zone scope: the one zone, each zone as its own file, or (PDF) one file with a page
    /// per zone (D195). Never remembered, like the zone scope itself.
    public var zones = ZoneExport.one
    public enum ZoneExport: String, CaseIterable, Sendable { case one, each, pages }
    /// Interactive HTML (M43).
    public var html = HTMLOptions()
    public init() {}

    /// What an interactive export holds. Branch and zone scopes come from `image.scope`;
    /// at canvas scope, `document` picks every canvas or just this one.
    public struct HTMLOptions: Equatable, Sendable {
        public var document = true
        public var notes = true
        public var comments = true
        public var attachments = false
        /// Both layouts (As saved and Everything); off, only as saved.
        public var expanded = true
        public init() {}
    }
}

/// Map Shot (⌃⌘M, artboard 51).
public struct MapShotState: Equatable, Sendable {
    public enum Aspect: String, CaseIterable, Sendable {
        case square = "1:1", fourThree = "4:3", sixteenTen = "16:10", sixteenNine = "16:9", free = "Free"
        public var ratio: CGFloat? {
            switch self {
            case .square: 1
            case .fourThree: 4.0 / 3
            case .sixteenTen: 16.0 / 10
            case .sixteenNine: 16.0 / 9
            case .free: nil
            }
        }
    }
    /// The frame in world points.
    public var rect: CGRect
    public var aspect: Aspect = .sixteenTen
    /// Frame colour behind the shot: theme canvas, a soft gradient, or black.
    public var frame = "canvas"
    public var padding: Double = 12
    public var shadow = true
    public var scale: Double = 2
}

public struct MergeSource: Identifiable, Equatable, Sendable {
    public var id: String { name }
    public var name: String
    public var kind: String
    public var detail: String
    public var canvases: [Canvas]
    public var assets: [String: Data]
    /// While a picture's text is being read: the share of its pages done (0–1).
    public var progress: Double?
    /// What its import converted, for the report after Merge (OPN-360); nil while it's read.
    public var report: ImportReport?
    /// The document it's from keeps AI on the device, and what it's merged into does then (D937).
    public var isLocked = false

    public static func == (a: MergeSource, b: MergeSource) -> Bool {
        a.name == b.name && a.detail == b.detail && a.progress == b.progress && a.canvases == b.canvases
            && a.report == b.report && a.isLocked == b.isLocked
    }
}

public struct MergeState: Equatable, Sendable {
    public var intoThisCanvas = false
    public var mapOfContent = true
    public var sources: [MergeSource] = []

    /// A picture is still being read.
    public var reading: Bool { sources.contains { $0.progress != nil } }
}

extension CanvasController {
    // MARK: Export sheet (⇧⌘E)

    public func openExport(_ format: ExportFormat? = nil) {
        if mode == .edit { commitEdit() }
        var s = ExportState.remembered(format ?? ExportState.lastFormat(in: prefs.defaults), prefs: prefs)
        s.image.selection = selection.nodes
        if selection.nodes.count == 1, selection.primary != canvas.root, format == nil, s.image.scope == .selection {
            s.image.scope = .branch
        }
        exportState = s
    }

    public func closeExport() {
        if let s = exportState { s.remember(in: prefs.defaults) }
        exportState = nil
        onRestoreFocus?()
    }

    /// Updates the sheet (and the preview).
    public func setExport(_ s: ExportState) {
        var s = s
        s.image.selection = selection.nodes
        if let old = exportState, s.format != old.format {
            old.remember(in: prefs.defaults)
            let zone = s.image.scope == .zone
            s = ExportState.remembered(s.format, keeping: s, prefs: prefs)
            if zone { s.image.scope = .zone }
        }
        if s.zones == .pages, s.format != .pdf { s.zones = .each }
        exportState = s
    }

    /// Model to export from (with view-only state left out).
    var exportModel: DocumentModel { exportModel(exportState ?? ExportState()) }

    /// The exported copy: masked, without AI provenance or chats, per Settings.
    func exportModel(_ s: ExportState) -> DocumentModel {
        var m = store.model
        if store.ai.locksCloud, !m.aiLocalOnly {
            m.aiLocalOnly = true
            m.aiLockReason = AILockReason.sessionUnknown.rawValue
        }
        if s.mask {
            for (id, c) in m.canvases {
                var masked = Masker.maskedCopy(
                    c, hits: Masker.scan(c, options: maskOptions), id: id, options: maskOptions)
                masked.title = c.title
                m.canvases[id] = masked
            }
        }
        if prefs.bool("export.stripAI") {
            for (id, c) in m.canvases { for n in c.nodes.keys { m.canvases[id]?.nodes[n]?.ai = false } }
        }
        // Those that stay on this device aren't exported either (D896).
        m.chats = prefs.bool("privacy.removeChatsOnExport") ? [] : store.chatsForFile
        return m
    }

    /// The text a structural or document format produces (the preview and Copy).
    public func exportText(_ s: ExportState) -> String? {
        let c = exportModel(s).canvases[canvasID] ?? canvas
        let top: NodeID? = s.image.scope == .branch ? s.image.selection.first : nil
        switch s.format {
        case .mermaid: return MermaidFormat.export(c, flavour: s.mermaid)
        case .plantuml: return PlantUMLFormat.export(c)
        case .drawio: return DrawIOFormat.export(c, frames: drawioFrames())
        case .json:
            return s.yaml
                ? DocumentJSON.yaml(exportModel(s)) : DocumentJSON.export(exportModel(s), pretty: s.prettyJSON)
        case .opml: return OPMLFormat.export(c, from: top)
        case .markdown: return MarkdownFormat.export(c, from: top, options: s.markdown)
        case .csv: return CSVFormat.export(c)
        // Tab-separated rows: the preview, and Copy pastes straight into a spreadsheet.
        case .excel: return ExcelFormat.tsv(c)
        case .tasksCSV: return CSVFormat.export(c, tasksOnly: true)
        case .ics: return ICSFormat.export(c)
        case .svg: return SVGExporter.export(exportModel(s), canvas: canvasID, s.image, s.svg)
        default: return nil
        }
    }

    /// Node boxes and colours from the current layout, for draw.io.
    func drawioFrames() -> [NodeID: DrawIOFormat.Frame] {
        var out: [NodeID: DrawIOFormat.Frame] = [:]
        for (id, n) in scene.nodes where CanvasController.ghostIndex(id) == nil {
            let r = n.frame.rect
            out[id] = DrawIOFormat.Frame(
                x: Double(r.minX), y: Double(r.minY), width: Double(r.width), height: Double(r.height),
                fill: n.appearance.fill.representative.map(SVGExporter.hex), stroke: SVGExporter.hex(n.branchColor),
                shape: n.appearance.shape)
        }
        return out
    }

    /// The preview image for visual formats (scale 1 for speed; the size line shows the
    /// real output).
    public func exportPreview(_ s: ExportState) -> CGImage? {
        if s.format.isGantt {
            var o = s.gantt
            o.scale = 1
            return GanttExporter.image(self, exportCanvas(s), o)
        }
        guard
            s.format.isVisual || s.format == .word || s.format == .powerpoint || s.format == .keynote
                || s.format == .xmind || s.format == .html
        else {
            return nil
        }
        var o = s.image
        o.scale = 1
        return ImageExporter.image(exportModel(s), canvas: canvasID, o)
    }

    /// The current canvas as exported (masked per Settings).
    func exportCanvas(_ s: ExportState) -> Canvas { exportModel(s).canvases[canvasID] ?? canvas }

    /// "2880 × 1850 px · 412 KB".
    public func exportSizeLine(_ s: ExportState) -> String {
        if s.image.scope == .zone, s.format.isVisual, s.zones != .one {
            let n = canvas.zones.count
            return s.zones == .pages ? Loc.n("%lld page", "%lld pages", n) : Loc.n("%lld file", "%lld files", n)
        }
        switch s.format {
        case .ganttPNG, .ganttJPEG:
            let size = GanttExporter.pixelSize(self, exportCanvas(s), s.gantt)
            return Loc.f("%lld × %lld px", Int(size.width), Int(size.height))
        case .ganttPDF:
            return Loc.n("%lld task", "%lld tasks", TaskSchedule(exportCanvas(s)).spans.count)
        case .html:
            let bytes = Int64(exportHTML(s).utf8.count)
            return Loc.n("%lld topic", "%lld topics", htmlTopicCount(s)) + " · "
                + ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        case .xmind:
            let r = xmindReport(s)
            return Loc.n("%lld sheet", "%lld sheets", r.sheets) + " · " + Loc.n("%lld topic", "%lld topics", r.topics)
        case .png, .jpeg:
            let size = ImageExporter.pixelSize(exportModel, canvas: canvasID, s.image)
            let bytes = Int(size.width * size.height * (s.format == .png ? 0.33 : 0.12))
            return
                Loc.f(
                    "%lld × %lld px · ~%@", Int(size.width), Int(size.height),
                    ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))
        case .pdf:
            let r = ImageExporter.contentRect(exportModel, canvas: canvasID, s.image)
            return
                Loc.f(
                    "%lld × %lld pt · %@", Int(r.width), Int(r.height),
                    Loc.n("%lld page", "%lld pages", s.pdfScope == "all" ? exportModel.canvases.count : 1))
        default:
            if let t = exportText(s) {
                return
                    Loc.n("%lld line", "%lld lines", t.split(separator: "\n").count) + " · "
                    + ByteCountFormatter.string(fromByteCount: Int64(t.utf8.count), countStyle: .file)
            }
            return ""
        }
    }

    /// The file for the chosen format.
    public func exportData(_ s: ExportState) -> Data? {
        let m = exportModel(s)
        switch s.format {
        case .png: return ImageExporter.image(m, canvas: canvasID, s.image).map(ImageExporter.png)
        case .jpeg:
            let matte = s.image.background == .transparent ? RGBA(r: 1, g: 1, b: 1, a: 1) : scene.canvasColor
            return ImageExporter.image(m, canvas: canvasID, s.image).map {
                ImageExporter.jpeg($0, quality: s.jpegQuality, matte: matte)
            }
        case .pdf where s.image.scope == .zone:
            guard s.zones == .pages else {
                return PrintLayout.singlePage(m, canvas: canvasID, s.image, links: prefs.bool("export.pdfLinks"))
            }
            let pages = (m.canvases[canvasID]?.zones ?? []).map { z in
                var o = s.image
                o.zone = z.id
                return o
            }
            return PrintLayout.pages(m, canvas: canvasID, pages, links: prefs.bool("export.pdfLinks"))
        case .pdf:
            switch s.pdfScope {
            case "presentation": return SlideExporter.pdf(SlideExporter.renderSlides(m, canvas: canvasID))
            case "all":
                var o = s.image
                o.scope = .canvas
                return Self.pdfPages(m.canvasOrder.compactMap { ImageExporter.pdfPicture(m, canvas: $0, o) })
            default: return PrintLayout.singlePage(m, canvas: canvasID, s.image, links: prefs.bool("export.pdfLinks"))
            }
        case .word:
            var images: [CanvasID: (Data, Int, Int)] = [:]
            var o = s.image
            o.scope = .canvas
            o.scale = 2
            for id in m.canvasOrder {
                if let img = ImageExporter.image(m, canvas: id, o) {
                    images[id] = (ImageExporter.png(img), img.width, img.height)
                }
            }
            return WordFormat.export(
                m, images: images.mapValues { (png: $0.0, width: $0.1, height: $0.2) }, typeset: Self.wordFormula,
                textMath: prefs.bool("editing.typesetMath"))
        case .ganttPNG: return GanttExporter.data(self, exportCanvas(s), s.gantt)
        case .ganttJPEG: return GanttExporter.data(self, exportCanvas(s), s.gantt, jpeg: s.jpegQuality)
        case .ganttPDF: return GanttExporter.pdf(self, exportCanvas(s), s.gantt)
        case .powerpoint, .keynote:
            let slides = SlideExporter.renderSlides(m, canvas: canvasID)
            // From the export model, so a masked export masks the titles and notes too.
            let playing = m.canvases[canvasID].map { Deck.slides($0).filter { !$0.skipped } } ?? []
            return SlideExporter.pptx(slides, titles: playing.map(\.title), notes: playing.map(\.note))
        case .excel: return ExcelFormat.export(m)
        case .html: return Data(HTMLExporter.export(m, viewerOptions(s), prefs: prefs).utf8)
        case .xmind: return xmindExport(m, xmind8: s.xmind8).data
        default:
            return exportText(s).map { Data($0.utf8) }
        }
    }

    /// The interactive export's options for the sheet's state (M43).
    func viewerOptions(_ s: ExportState) -> ViewerBundle.Options {
        var o = ViewerBundle.Options()
        switch s.image.scope {
        case .branch, .selection:
            o.scope = s.image.selection.first.map { .branch(canvasID, $0) } ?? .canvas(canvasID)
        case .zone:
            o.scope = s.image.zone.map { .zone(canvasID, $0) } ?? .canvas(canvasID)
        case .canvas:
            o.scope = s.html.document ? .document : .canvas(canvasID)
        }
        o.notes = s.html.notes
        o.comments = s.html.comments
        o.attachments = s.html.attachments
        o.expanded = s.html.expanded
        o.theme = s.image.theme
        return o
    }

    /// The interactive HTML page for the sheet's state.
    public func exportHTML(_ s: ExportState) -> String {
        HTMLExporter.export(exportModel(s), viewerOptions(s), prefs: prefs)
    }

    /// Topics an interactive export holds.
    func htmlTopicCount(_ s: ExportState) -> Int {
        let o = viewerOptions(s)
        let m = exportModel(s)
        return ViewerBundle.canvasIDs(m, o.scope).reduce(0) { n, id in
            guard let c = m.canvases[id] else { return n }
            return n + (ImageExporter.keep(c, ViewerBundle.imageOptions(o.scope, theme: nil))?.count ?? c.nodes.count)
        }
    }

    /// Bytes of the attachments an interactive export would include.
    public func htmlAttachmentBytes(_ s: ExportState) -> Int {
        let m = exportModel(s)
        var names = Set<String>()
        for id in ViewerBundle.canvasIDs(m, viewerOptions(s).scope) {
            guard let c = m.canvases[id] else { continue }
            for n in c.nodes.values { for a in n.attachments { names.insert(a.asset) } }
        }
        return names.reduce(0) { $0 + (m.assets[$1]?.count ?? 0) }
    }

    /// What the Xmind export leaves out, for the version the sheet is set to.
    func xmindReport(_ s: ExportState) -> ExportReport {
        s.xmind8 ? XmindWriter.reportXMind8(exportModel(s)) : XmindWriter.report(exportModel(s))
    }

    /// What the canvas's Mermaid text leaves out, in the flavour the sheet is set to (D780).
    func mermaidReport(_ s: ExportState) -> ExportReport {
        MermaidFormat.report(exportModel(s).canvases[canvasID] ?? canvas, flavour: s.mermaid)
    }

    /// "Saved for XMind 8", with how much wasn't carried over when anything wasn't.
    func done(_ said: String, _ report: ExportReport) -> String {
        let n = report.notConverted
        return n == 0
            ? said : Loc.f("%@ · %@", said, Loc.n("%lld item not carried over", "%lld items not carried over", n))
    }

    /// The whole document as an Xmind file (M15), or an XMind 8 file (M18), with the first
    /// canvas as its thumbnail.
    func xmindExport(_ m: DocumentModel, xmind8: Bool = false) -> XmindWriter.Result {
        var o = ImageExporter.Options()
        o.scale = 1
        o.padding = 24
        let first = m.canvasOrder.first ?? canvasID
        let r = ImageExporter.contentRect(m, canvas: first, o)
        o.scale = min(1, 600 / max(Double(r.width), 1))
        let thumb = ImageExporter.image(m, canvas: first, o).map(ImageExporter.png)
        return xmind8 ? XmindWriter.exportXMind8(m, thumbnail: thumb) : XmindWriter.export(m, thumbnail: thumb)
    }

    /// A formula for Word (M48): its glyphs as an SVG, and a PNG at 4× for Word before 2016.
    static func wordFormula(_ source: String, display: Bool, size: Double) -> WordFormat.Formula? {
        guard case .glyphs(let g)? = MathEngine.waiting({ MathEngine.shared.result(source, display: display) }) else {
            return nil
        }
        let em = MathText.fontSize(for: Fonts.system(CGFloat(size)))
        let s = g.size(em)
        let k: CGFloat = 4
        guard s.width > 0, s.height > 0,
            let ctx = CGContext(
                data: nil, width: Int(ceil(s.width * k)), height: Int(ceil(s.height * k)), bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)
        else { return nil }
        ctx.scaleBy(x: k, y: k)
        let black = CGColor(gray: 0, alpha: 1)
        g.draw(in: ctx, at: CGPoint(x: 0, y: g.depth * em), fontSize: em, color: black, flipped: false)
        guard let img = ctx.makeImage() else { return nil }
        return WordFormat.Formula(
            svg: Data(g.svg(fontSize: em, color: RGBA(r: 0, g: 0, b: 0, a: 1)).utf8), png: ImageExporter.png(img),
            width: s.width, height: s.height, depth: g.depth * em)
    }

    static func pdfPages(_ pictures: [ImageExporter.PDFPicture]) -> Data {
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
            let ctx = CGContext(consumer: consumer, mediaBox: nil, nil)
        else { return Data() }
        for p in pictures {
            let img = p.image
            var box = CGRect(x: 0, y: 0, width: CGFloat(img.width) / 2, height: CGFloat(img.height) / 2)
            ctx.beginPDFPage(
                [kCGPDFContextMediaBox as String: Data(bytes: &box, count: MemoryLayout<CGRect>.size)] as CFDictionary)
            ctx.draw(img, in: box)
            ImageExporter.drawFormulas(
                p.formulas, in: ctx, from: p.rect, scale: p.scale / 2,
                topLeft: CGPoint(x: p.topLeft.x / 2, y: p.topLeft.y / 2))
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return data as Data
    }

    public var exportFileName: String {
        let t = canvas.title.isEmpty ? canvas.nodes[canvas.root]?.text ?? "Map" : canvas.title
        return t.replacingOccurrences(of: "/", with: "-")
    }

    /// Export… (save panel in the app).
    public func runExport(_ s: ExportState) {
        s.remember(in: prefs.defaults)
        if s.image.scope == .zone, s.zones == .each, s.format.isVisual {
            exportState = nil
            onSaveFolder?(zoneFiles(s))
            return
        }
        if s.split, s.format == .png || s.format == .jpeg, s.image.scope == .canvas {
            exportState = nil
            splitByBranch()
            return
        }
        guard let data = exportData(s) else {
            showToast(Loc.t("Nothing to export"))
            return
        }
        let name =
            exportFileName
            + (s.image.scope == .branch
                ? " – " + (canvas.nodes[s.image.selection.first ?? canvas.root]?.text ?? "")
                : s.image.scope == .zone
                    ? " – "
                        + (s.zones == .pages
                            ? Loc.t("Zones") : canvas.zones.first { $0.id == s.image.zone }?.title ?? "") : "")
        exportState = nil
        onSaveFile?(data, name + "." + (s.format == .json && s.yaml ? "yaml" : s.format.fileExt))
        if s.format == .keynote { showToast(Loc.t("Keynote opens this .pptx directly")) }
        if s.format == .xmind {
            let saved = s.xmind8 ? Loc.t("Saved for XMind 8") : Loc.t("Saved for Xmind 2020 or later")
            showToast(done(saved, xmindReport(s)))
        }
        if s.format == .mermaid {
            let report = mermaidReport(s)
            if report.notConverted > 0 { showToast(done(Loc.t("Saved as Mermaid"), report)) }
        }
    }

    /// Copy (the sheet's left button): an image or text on the clipboard.
    public func copyExport(_ s: ExportState) {
        s.remember(in: prefs.defaults)
        let pb = pasteboard
        pb.clearContents()
        if s.format == .ganttPNG || s.format == .ganttJPEG, let d = GanttExporter.data(self, exportCanvas(s), s.gantt) {
            pb.setData(d, forType: .png)
            showToast(Loc.t("Copied image"))
        } else if s.format.isVisual, s.format != .svg {
            if let img = ImageExporter.image(exportModel, canvas: canvasID, s.image) {
                pb.setData(ImageExporter.png(img), forType: .png)
                showToast(Loc.t("Copied image"))
            }
        } else if let t = exportText(s) {
            pb.setString(t, forType: .string)
            let copied = Loc.f("Copied %@", s.format.title)
            showToast(s.format == .mermaid ? done(copied, mermaidReport(s)) : copied)
        }
    }

    // MARK: Split by branch, branch export (artboard 51)

    public func splitByBranch() {
        var o = exportState?.image ?? ImageExporter.Options()
        o.scale = max(o.scale, 2)
        let files = ImageExporter.splitByBranch(exportModel, canvas: canvasID, o)
        guard !files.isEmpty else {
            showToast(Loc.t("This canvas has no branches"))
            return
        }
        onSaveFolder?(files.map { ($0.name, $0.png) })
    }

    public func exportBranch(_ format: ExportFormat) {
        var s = ExportState.remembered(format, prefs: prefs)
        s.image.scope = .branch
        s.image.selection = [selection.primary]
        runExport(s)
    }

    // MARK: Zones (D155)

    /// The zone a zone command acts on: the selected zone, else the zone holding the
    /// selected topic.
    public var targetZone: String? {
        if case .zone(let id)? = selectedElement { return id }
        let parents = canvas.parentMap()
        var top = selection.primary
        while let p = parents[top] { top = p }
        return canvas.zones.first { $0.members.contains(top) }?.id
    }

    /// Export Zone…: the export sheet on a visual format, scoped to the zone.
    public func exportZone(_ id: String? = nil) {
        guard let zone = id ?? targetZone, canvas.zones.contains(where: { $0.id == zone }) else {
            showToast(Loc.t("Select a zone first"))
            return
        }
        let last = ExportState.lastFormat(in: prefs.defaults)
        openExport(last.isVisual ? last : .png)
        exportState?.image.scope = .zone
        exportState?.image.zone = zone
        exportState?.pdfScope = "canvas"
        exportState?.split = false
    }

    /// Export Each Zone…: the export sheet in zone scope, set to write one file per zone.
    public func exportEachZone() {
        guard let first = targetZone ?? canvas.zones.first?.id else {
            showToast(Loc.t("This canvas has no zones"))
            return
        }
        exportZone(first)
        exportState?.zones = .each
    }

    /// Each zone as its own file in the sheet's format, named after its title (D195).
    public func zoneFiles(_ s: ExportState) -> [(String, Data)] {
        let zones = canvas.zones
        let names = ImageExporter.fileNames(zones.map(\.title), fallback: Loc.t("Zone"))
        var out: [(String, Data)] = []
        for (z, name) in zip(zones, names) {
            var x = s
            x.image.scope = .zone
            x.image.zone = z.id
            x.zones = .one
            if let d = exportData(x) { out.append((name + "." + x.format.fileExt, d)) }
        }
        return out
    }

    /// Print Zone…: the print sheet showing only the zone.
    public func printZone(_ id: String? = nil) {
        guard let zone = id ?? targetZone, canvas.zones.contains(where: { $0.id == zone }) else {
            showToast(Loc.t("Select a zone first"))
            return
        }
        openPrint()
        printState?.content = .zone
        printState?.zone = zone
    }

    /// ⌃⌘C: the selection (or its branch) as an image; Map Shot owns ⌃⌘C while it's open.
    public func copyAsImage() {
        var o = ImageExporter.Options()
        o.scope = selection.nodes.count > 1 ? .selection : selection.primary == canvas.root ? .canvas : .branch
        o.selection = selection.nodes
        guard let img = ImageExporter.image(exportModel, canvas: canvasID, o) else { return }
        let pb = pasteboard
        pb.clearContents()
        pb.setData(ImageExporter.png(img), forType: .png)
        showToast(Loc.t("Copied as image"))
    }

    public func copyAsMarkdown() {
        let pb = pasteboard
        pb.clearContents()
        let top = selection.primary == canvas.root ? nil : selection.primary
        pb.setString(MarkdownFormat.export(canvas, from: top), forType: .string)
        showToast(Loc.t("Copied as Markdown"))
    }

    // MARK: Copy, cut and paste topics

    public func copySelection() {
        if !selectedZones.isEmpty {
            copyZones(selectedZones)
            return
        }
        let ids = selection.nodes.filter { canvas.nodes[$0] != nil }
        guard !ids.isEmpty else { return }
        let f = canvas.fragment(ids)
        let pb = pasteboard
        pb.clearContents()
        pb.setData(CanonicalJSON.data(f.json), forType: .nexusFragment)
        // Where it came from, so a paste back here keeps dependencies outside the copy (D230).
        pb.setString(fragmentSource, forType: .nexusFragmentSource)
        var text = ""
        for top in f.nodes[f.root]?.children ?? [] { text += IndentedText.export(f, from: top) }
        pb.setString(text, forType: .string)
    }

    public func cutSelection() {
        let zones = selectedZones
        if !zones.isEmpty {
            copyZones(zones)
            removeZonesWithContents(zones, zones.count > 1 ? Loc.t("Cut Zones") : Loc.t("Cut Zone"))
            return
        }
        copySelection()
        let ids = selection.nodes.filter { $0 != canvas.root }
        guard !ids.isEmpty else { return }
        perform(Loc.t("Cut"), selectionAfter: { Selection($0) }) { e in try e.delete(ids) }
    }

    /// ⌘V: copied topics, Markdown, indented text, OPML or Mermaid become a branch under
    /// the selection (one undo); one line becomes a topic; an image goes on the topic.
    public func paste() {
        if mode == .edit { return }
        let pb = pasteboard
        let parent = selection.primary
        if let data = pb.data(forType: .nexusFragment), let v = try? CanonicalJSON.parse(data),
            let f = try? Canvas(json: v, path: "clipboard")
        {
            if !f.zones.isEmpty {
                pasteZones(f)
                return
            }
            let same = pb.string(forType: .nexusFragmentSource) == fragmentSource
            perform(
                Loc.t("Paste"),
                selectionAfter: { (ids: [NodeID]) in Selection(primary: ids.first ?? parent, nodes: ids) }
            ) { e in
                let before = e.canvas
                let ids = try e.paste(f, under: parent, sameCanvas: same)
                try LongestChain.checkPaste(from: before, to: e.canvas)
                return ids
            }
            return
        }
        if let text = pb.string(forType: .string), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if let (ic, _) = Interchange.parsePasted(text) {
                let f = CanvasBuilder.fragment(
                    ic, id: canvasID, levels: Canvas.maxDepth - canvas.depth(of: parent) - 1)
                perform(
                    Loc.t("Paste Outline"),
                    selectionAfter: { (ids: [NodeID]) in Selection(primary: ids.first ?? parent, nodes: ids) }
                ) { e in
                    let before = e.canvas
                    let ids = try e.paste(f, under: parent)
                    try LongestChain.checkPaste(from: before, to: e.canvas)
                    return ids
                }
            } else {
                let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
                perform(Loc.t("Paste"), selectionAfter: { Selection($0) }) { e in
                    let before = e.canvas
                    let id = try e.addChild(of: parent, text: line)
                    try LongestChain.checkPaste(from: before, to: e.canvas)
                    return id
                }
            }
            return
        }
        for type in [PasteboardType.png, .tiff] {
            if let data = pb.data(forType: type), let (png, size) = ImageExporter.png(fromImage: data) {
                setImage(png, ext: "png", size: size, on: parent)
                return
            }
        }
    }

    // MARK: Copy, cut, paste and duplicate zones (D196)

    /// Identifies this canvas in this open document, so a paste can tell it's going back
    /// where it came from.
    var fragmentSource: String { store.sessionID + "/" + canvasID.rawValue }

    /// Copy on a zone: the zone, its members' branches and the relationships touching them.
    public func copyZone(_ id: String) { copyZones([id]) }

    /// Copy on several selected zones (D228): one fragment holding them all, so a
    /// relationship between two of them joins the two copies.
    public func copyZones(_ ids: [String]) {
        let ids = ids.filter { id in canvas.zones.contains { $0.id == id } }
        guard !ids.isEmpty else { return }
        let f = canvas.zoneFragment(ids)
        let pb = pasteboard
        pb.clearContents()
        pb.setData(CanonicalJSON.data(f.json), forType: .nexusFragment)
        pb.setString(fragmentSource, forType: .nexusFragmentSource)
        var text = ""
        for top in f.floating { text += IndentedText.export(f, from: top) }
        pb.setString(text, forType: .string)
    }

    /// Cut's second half: the zones and their contents go, one undo step.
    func removeZonesWithContents(_ ids: [String], _ name: String) {
        let zones = canvas.zones.filter { ids.contains($0.id) }
        guard !zones.isEmpty else { return }
        let root = canvas.root
        perform(name, selectionAfter: { Selection(root) }) { e in
            for z in zones { e.removeZone(z.id) }
            let members = zones.flatMap(\.members)
            if !members.isEmpty { _ = try e.delete(members) }
        }
        selectElement(nil)
    }

    /// Pastes copied zones with the top-left corner of their bounds where a new floating
    /// topic would go, and selects them. Relationships to topics or zones outside the copy
    /// survive only when pasting back into the canvas it came from.
    func pasteZones(_ f: Canvas) {
        let same = pasteboard.string(forType: .nexusFragmentSource) == fragmentSource
        let p = floatingPlacement?() ?? defaultFloatingPoint()
        let ids = perform(f.zones.count > 1 ? Loc.t("Paste Zones") : Loc.t("Paste Zone")) { e in
            try e.pasteCheckedZones(f, at: CanvasPoint(x: Double(p.x), y: Double(p.y)), sameCanvas: same)
        }
        if let ids, !ids.isEmpty { selectZones(ids) }
    }

    /// Duplicate Zone (and ⌘D on a selected zone): a copy beside the original, keeping
    /// relationships to the rest of the canvas. With several zones selected, they're
    /// copied together, beside the rightmost of them (D228).
    public func duplicateZone(_ id: String? = nil) {
        var ids = (id ?? targetZone).map { [$0] } ?? []
        if selectedZones.count > 1, id.map(selectedZones.contains) ?? true { ids = selectedZones }
        let zones = canvas.zones.filter { ids.contains($0.id) }
        guard let left = zones.map(\.origin.x).min(), let right = zones.map({ $0.origin.x + $0.width }).max() else {
            showToast(Loc.t("Select a zone first"))
            return
        }
        let f = canvas.zoneFragment(ids)
        let name = zones.count > 1 ? Loc.t("Duplicate Zones") : Loc.t("Duplicate Zone")
        let copies = perform(name) { e in e.pasteZones(f, by: right - left + 40, 0, sameCanvas: true) }
        if let copies, !copies.isEmpty { selectZones(copies) }
    }

    // MARK: Map Shot (⌃⌘M)

    public func openMapShot() {
        if mode == .edit { commitEdit() }
        let b = scene.bounds.insetBy(dx: -40, dy: -40)
        var r = b.isNull ? CGRect(x: -400, y: -250, width: 800, height: 500) : b
        let ratio = MapShotState.Aspect.sixteenTen.ratio!
        if r.width / r.height > ratio {
            let h = r.width / ratio
            r = CGRect(x: r.minX, y: r.midY - h / 2, width: r.width, height: h)
        } else {
            let w = r.height * ratio
            r = CGRect(x: r.midX - w / 2, y: r.minY, width: w, height: r.height)
        }
        mapShot = MapShotState(rect: r.integral)
    }

    public func closeMapShot() {
        mapShot = nil
        onRestoreFocus?()
    }

    /// Keeps the frame's ratio when an aspect is chosen.
    public func setMapShotAspect(_ a: MapShotState.Aspect) {
        guard var s = mapShot else { return }
        s.aspect = a
        if let k = a.ratio {
            let c = CGPoint(x: s.rect.midX, y: s.rect.midY)
            let w = max(s.rect.width, s.rect.height * k)
            s.rect = CGRect(x: c.x - w / 2, y: c.y - w / k / 2, width: w, height: w / k).integral
        }
        mapShot = s
    }

    /// The shot as PNG: the framed area with optional padding frame and shadow.
    public func mapShotImage(_ s: MapShotState) -> CGImage? {
        var o = ImageExporter.Options()
        o.scale = s.scale
        guard let shot = ImageExporter.image(exportModel, canvas: canvasID, o, crop: s.rect) else { return nil }
        guard s.padding > 0 || s.frame != "canvas" else { return shot }
        let k = CGFloat(s.scale)
        let pad = CGFloat(s.padding) * k
        let w = CGFloat(shot.width) + pad * 2
        let h = CGFloat(shot.height) + pad * 2
        guard
            let ctx = CGContext(
                data: nil, width: Int(w), height: Int(h), bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)
        else { return shot }
        switch s.frame {
        case "gradient":
            let colors = [RGBA(hex: "#C9C3F7").cgColor, RGBA(hex: "#BFE7E3").cgColor] as CFArray
            if let g = CGGradient(
                colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors, locations: [0, 1])
            {
                ctx.drawLinearGradient(g, start: .zero, end: CGPoint(x: w, y: h), options: [])
            }
        case "black":
            ctx.setFillColor(RGBA(hex: "#1D1D22").cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        default:
            ctx.setFillColor(scene.canvasColor.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        }
        let inner = CGRect(x: pad, y: pad, width: CGFloat(shot.width), height: CGFloat(shot.height))
        if s.shadow && s.frame != "canvas" {
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -6 * k), blur: 18 * k, color: CGColor(gray: 0, alpha: 0.25))
            ctx.setFillColor(scene.canvasColor.cgColor)
            ctx.addPath(CGPath(roundedRect: inner, cornerWidth: 10 * k, cornerHeight: 10 * k, transform: nil))
            ctx.fillPath()
            ctx.restoreGState()
        }
        ctx.saveGState()
        if s.frame != "canvas" {
            ctx.addPath(CGPath(roundedRect: inner, cornerWidth: 10 * k, cornerHeight: 10 * k, transform: nil))
            ctx.clip()
        }
        ctx.draw(shot, in: inner)
        ctx.restoreGState()
        return ctx.makeImage()
    }

    /// Keyboard first: arrows move the frame (⇧ by 50), ⌥-arrows resize it, 1–5 pick an
    /// aspect, ↩ copy & save, ⌥↩ copy only, Esc cancels.
    func handleMapShotKey(_ chord: KeyChord) -> Bool {
        guard var s = mapShot else { return false }
        let step: CGFloat = chord.modifiers.contains(.shift) ? 50 : 10
        let resize = chord.modifiers.contains(.option)
        var dx: CGFloat = 0
        var dy: CGFloat = 0
        switch chord.key {
        case .escape:
            closeMapShot()
            return true
        case .return:
            commitMapShot(copyOnly: chord.modifiers.contains(.option))
            return true
        case .left: dx = -step
        case .right: dx = step
        case .up: dy = -step
        case .down: dy = step
        case .character(let c) where ("1"..."5").contains(c):
            setMapShotAspect(MapShotState.Aspect.allCases[Int(String(c))! - 1])
            return true
        default:
            return chord.modifiers.contains(.command) ? false : true
        }
        if resize {
            var w = max(80, s.rect.width + dx * 2)
            var h = max(60, s.rect.height + dy * 2)
            if let k = s.aspect.ratio { if dx != 0 { h = w / k } else { w = h * k } }
            s.rect = CGRect(x: s.rect.midX - w / 2, y: s.rect.midY - h / 2, width: w, height: h).integral
        } else {
            s.rect = s.rect.offsetBy(dx: dx, dy: dy)
        }
        mapShot = s
        return true
    }

    public func setMapShot(_ s: MapShotState) { mapShot = s }

    /// ↩ copies and saves to the Map Shot folder; ⌥↩ copies only.
    public func commitMapShot(copyOnly: Bool = false) {
        guard let s = mapShot, let img = mapShotImage(s) else { return }
        let png = ImageExporter.png(img)
        let pb = pasteboard
        pb.clearContents()
        pb.setData(png, forType: .png)
        mapShot = nil
        onRestoreFocus?()
        if copyOnly {
            showToast(Loc.t("Map Shot copied"))
        } else {
            let f = DateFormatter()
            f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
            onSaveMapShot?(png, "Map Shot \(f.string(from: Date())).png")
        }
    }

    // MARK: Print (⌘P)

    public func openPrint(branch: Bool = false) {
        if mode == .edit { commitEdit() }
        var o = PrintLayout.Options()
        // Settings › Export › PDF & print.
        o.content = prefs.string("export.pdfContent") == "outline" ? .outline : .canvas
        o.paper = PrintLayout.Paper(rawValue: prefs.string("export.pageSize")) ?? .a4
        o.fitPage = prefs.string("export.pdfFit") == "fit"
        o.tile = prefs.string("export.pdfFit") == "tile"
        o.notesAppendix = prefs.bool("export.notesAppendix")
        if branch, selection.primary != canvas.root {
            o.content = .branch
            o.branch = selection.primary
        }
        o.branch = o.branch ?? (selection.primary == canvas.root ? nil : selection.primary)
        printState = o
    }

    public func closePrint() {
        printState = nil
        onRestoreFocus?()
    }

    public func printPDF(_ o: PrintLayout.Options) -> (data: Data, pages: Int) {
        var o = o
        o.typesetMath = prefs.bool("editing.typesetMath")
        return PrintLayout.pdf(exportModel, canvas: canvasID, o)
    }

    public func runPrint(_ o: PrintLayout.Options, savePDF: Bool = false) {
        let (data, _) = printPDF(o)
        printState = nil
        if savePDF { onSaveFile?(data, exportFileName + ".pdf") } else { onPrintPDF?(data, exportFileName) }
    }

    // MARK: Merge (Tools › Merge…, artboard 50)

    public func openMerge() {
        if mode == .edit { commitEdit() }
        mergeState = MergeState()
    }

    public func closeMerge() {
        for task in mergeReads.values { task.cancel() }
        mergeReads = [:]
        mergeState = nil
        onRestoreFocus?()
    }

    /// Reads a document chosen in the merge sheet (.nexus, .xmind, OPML, Markdown and the
    /// other importable formats). A picture or PDF is read off the main thread, its row
    /// showing the pages done (D191); the returned task finishes when it's read.
    @discardableResult public func addMergeSource(_ url: URL) -> Task<Void, Never>? {
        guard mergeState != nil else { return nil }
        do {
            let name = url.lastPathComponent
            var files: [String: Data]?
            var data: Data?
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                let w = try FileWrapper(url: url, options: .immediate)
                files = Self.flatten(w)
            } else {
                data = try Data(contentsOf: url)
            }
            if let data, ImageToMap.isImage(name: name) { return readMergeImage(data, name: name) }
            addMergeSource(name: name, try Interchange.importFile(name: name, data: data, files: files))
        } catch {
            showToast(url.lastPathComponent + ": " + String(describing: error))
        }
        return nil
    }

    /// The iPad's `addMergeSource(_:)`: the file is read and converted off the main actor, inside
    /// its security-scoped access (`FileImport`, OPN-373). Its row shows at once and Merge waits
    /// for it. The returned task ends when the file has been read; a picture's text comes after.
    @discardableResult
    public func readMergeSource(_ url: URL, with file: FileImport = FileImport()) -> Task<Void, Never>? {
        guard mergeState != nil else { return nil }
        let name = url.lastPathComponent
        startMergeRow(name, detail: Loc.f("Reading %@", name))
        let task = file.start(url) { [weak self] result in
            // Its row was removed, or the sheet closed.
            guard let self, !Task.isCancelled else { return }
            self.mergeReads[name] = nil
            switch result {
            case .success(.document(let im)): self.addMergeSource(name: name, im)
            case .success(.image(let data)): _ = self.readMergeImage(data, name: name)
            case .failure(let error):
                self.mergeState?.sources.removeAll { $0.name == name }
                self.showToast(name + ": " + String(describing: error))
            }
        }
        mergeReads[name] = task
        return task
    }

    /// A row for a file that's being read, in place of one with its name.
    private func startMergeRow(_ name: String, detail: String) {
        mergeReads.removeValue(forKey: name)?.cancel()
        mergeState?.sources.removeAll { $0.name == name }
        mergeState?.sources.append(
            MergeSource(
                name: name, kind: Self.mergeKind(name), detail: detail, canvases: [], assets: [:], progress: 0))
    }

    /// The two letters on a file's row.
    private static func mergeKind(_ name: String) -> String {
        let format = InterchangeFormat.detect(name: name)
        return switch format {
        case .nexus?: "NX"
        case .xmind?: "XM"
        case .markdown?: "MD"
        case .opml?: "OP"
        default: String((format?.title ?? "??").prefix(2)).uppercased()
        }
    }

    func readMergeImage(_ data: Data, name: String) -> Task<Void, Never> {
        startMergeRow(name, detail: Loc.t("Reading the text in the image…"))
        let refine = prefs.bool(ImageToMap.refineKey)
        let (seals, read) = (aiSeals, mediaAI.readImage)
        let task = Task { @MainActor [weak self] in
            do {
                let im = try await read(
                    data, name, refine,
                    { done, total in Task { @MainActor in self?.mergeProgress(name, done: done, of: total) } }, nil)
                guard !Task.isCancelled else { return }
                if self?.aiSeals == seals {
                    self?.addMergeSource(name: name, im)
                } else {
                    // The document was sealed meanwhile: nothing comes into it, and Merge doesn't wait.
                    self?.mergeState?.sources.removeAll { $0.name == name }
                }
            } catch {
                guard !Task.isCancelled else { return }
                self?.mergeState?.sources.removeAll { $0.name == name }
                self?.sayAI(name + ": " + String(describing: error), since: seals)
            }
            self?.mergeReads[name] = nil
        }
        mergeReads[name] = task
        return task
    }

    func mergeProgress(_ name: String, done: Int, of total: Int) {
        guard let i = mergeState?.sources.firstIndex(where: { $0.name == name && $0.progress != nil }) else { return }
        mergeState?.sources[i].progress = Double(done) / Double(max(total, 1))
        if total > 1 {
            mergeState?.sources[i].detail = Loc.f("Reading page %lld of %lld…", min(done + 1, total), total)
        }
    }

    func addMergeSource(name: String, _ im: Imported) {
        let fmt = InterchangeFormat.detect(name: name)
        let topics = im.canvases.reduce(0) { $0 + $1.nodes.count }
        let detail: String =
            switch fmt {
            case .nexus?:
                "\(Loc.n("%lld topic", "%lld topics", topics)) · \(Loc.n("%lld canvas", "%lld canvases", im.canvases.count))"
            case .markdown?:
                Loc.n("%lld heading", "%lld headings", im.canvases.first.map { $0.nodes.count - 1 } ?? 0)
            case .image? where im.canvases.count > 1:
                Loc.f(
                    "%@ · %@ import", Loc.n("%lld canvas", "%lld canvases", im.canvases.count),
                    InterchangeFormat.image.title)
            default: Loc.f("%@ · %@ import", Loc.n("%lld topic", "%lld topics", topics), fmt?.title ?? "")
            }
        let source = MergeSource(
            name: name, kind: Self.mergeKind(name), detail: detail, canvases: im.canvases, assets: im.assets,
            report: im.report, isLocked: im.isLocked)
        if let i = mergeState?.sources.firstIndex(where: { $0.name == name }) {
            mergeState?.sources[i] = source
        } else {
            mergeState?.sources.append(source)
        }
    }

    static func flatten(_ w: FileWrapper, prefix: String = "") -> [String: Data] {
        var out: [String: Data] = [:]
        for (name, child) in w.fileWrappers ?? [:] {
            let path = prefix.isEmpty ? name : "\(prefix)/\(name)"
            if child.isDirectory {
                out.merge(flatten(child, prefix: path)) { a, _ in a }
            } else if let d = child.regularFileContents {
                out[path] = d
            }
        }
        return out
    }

    public func removeMergeSource(_ name: String) {
        mergeReads.removeValue(forKey: name)?.cancel()
        mergeState?.sources.removeAll { $0.name == name }
    }

    /// Why no file of a merge was merged, as the toast says it.
    private struct NotMerged: Error, CustomStringConvertible { let description: String }

    /// Merge · one undo.
    public func applyMerge() {
        guard let m = mergeState, !m.sources.isEmpty, !m.reading else { return }
        // The sheet closes, and what the imports converted is said, only once the merge applied:
        // turned away (read-only), it keeps what was chosen.
        if m.intoThisCanvas {
            let target = canvas.root
            var brought: [String] = []
            for s in m.sources {
                for (k, v) in s.assets where store.model.assets[k] == nil {
                    store.updateDocument { $0.assets[k] = v }
                    brought.append(k)
                }
            }
            let grafted = perform(
                Loc.t("Merge Documents"),
                selectionAfter: { (ids: [NodeID]) in Selection(primary: ids.first ?? target, nodes: ids) }
            ) { e in
                var out: [NodeID] = []
                for s in m.sources {
                    let before = e.canvas
                    for c in s.canvases {
                        out.append(try e.graft(c, top: c.root, under: target))
                        for f in c.floating { out.append(try e.graft(c, top: f, under: target)) }
                    }
                    // Measured with what it is joined to here, which its import couldn't do (D914, D924).
                    do {
                        try LongestChain.checkPaste(from: before, to: e.canvas, name: s.name)
                    } catch {
                        // It names one file, and the others aren't merged either.
                        throw NotMerged(description: Loc.f("%@. Nothing was merged.", String(describing: error)))
                    }
                }
                return out
            }
            guard grafted != nil else {
                if !brought.isEmpty { store.updateDocument { d in for k in brought { d.assets[k] = nil } } }
                return
            }
            if m.sources.contains(where: \.isLocked) { store.takeLockOfMergedFile() }
            mergeState = nil
            showMergeReport(m)
            showToast(
                Loc.n(
                    "Merged %lld document into this canvas", "Merged %lld documents into this canvas",
                    m.sources.count))
            return
        }
        var focus = canvasID
        let merged = commitDocument("Merge Documents", focus: canvasID) { d in
            var added: [CanvasID] = []
            for s in m.sources { added += d.add(s.canvases, assets: s.assets) }
            if m.mapOfContent, !added.isEmpty {
                var index = Canvas(id: "moc", title: "Map of Content", rootText: "Map of Content")
                var undo = UndoStack()
                index.edit("Index", undo: &undo) { e in
                    for id in added {
                        guard let c = d.canvases[id] else { continue }
                        let t = try! e.addChild(of: e.canvas.root, text: c.nodes[c.root]?.text ?? c.title)
                        e.update(t) { $0.link = TopicLink.make(canvas: id, node: c.root) }
                    }
                }
                let ids = d.add([index])
                focus = ids[0]
            } else if let first = added.first {
                focus = first
            }
        }
        guard merged != nil else { return }
        if m.sources.contains(where: \.isLocked) { store.takeLockOfMergedFile() }
        mergeState = nil
        showMergeReport(m)
        if focus != canvasID { switchCanvas(to: focus) }
        showToast(Loc.n("Merged %lld document · one undo", "Merged %lld documents · one undo", m.sources.count))
    }

    /// What the merged files' imports converted (OPN-360). An OpenNexus document converts nothing,
    /// so it has a part in the report only if its own import had something to say.
    private func showMergeReport(_ m: MergeState) {
        let native = InterchangeFormat.nexus.title
        let reports = m.sources.compactMap(\.report)
            .filter { $0.format != native || !$0.lines.isEmpty || !$0.approximationLines.isEmpty }
        if let report = ImportReport.merged(reports) { showImportReport(report) }
    }

    // MARK: Canvas tab menu (artboard 50)

    /// ⌥⌘N: the selected topic's branch as a new canvas (the original stays).
    public func newCanvasFromTopic() {
        let id = selection.primary
        guard let n = canvas.nodes[id] else { return }
        let src = canvas
        var target = CanvasID("")
        let added = commitDocument(Loc.t("New Canvas from Topic"), focus: canvasID) { d in
            var c = Canvas(id: "tmp", title: n.text, type: src.type, rootText: n.text)
            c.style = src.style
            var undo = UndoStack()
            c.edit(Loc.t("Copy"), undo: &undo) { e in
                for ch in n.children { _ = try? e.graft(src, top: ch, under: e.canvas.root) }
                e.update(e.canvas.root) {
                    $0.note = n.note
                    $0.markers = n.markers
                    $0.labels = n.labels
                }
            }
            let at = d.canvasOrder.firstIndex(of: src.id)
            target = d.add([c], after: at)[0]
        }
        guard added != nil else { return }
        switchCanvas(to: target)
    }

    public func duplicateCanvas() {
        let src = canvas
        var target = CanvasID("")
        let added = commitDocument("Duplicate Canvas", focus: canvasID) { d in
            var c = src
            c.title = (src.title.isEmpty ? src.nodes[src.root]?.text ?? "Map" : src.title) + " copy"
            target = d.add([c], after: d.canvasOrder.firstIndex(of: src.id))[0]
        }
        guard added != nil else { return }
        switchCanvas(to: target)
    }

    public func renameCanvas(_ title: String) {
        perform(Loc.t("Rename Canvas")) { e in e.updateMeta { $0.title = title } }
    }

    /// Delete canvas…: one undo; the last canvas can't go.
    public func deleteCanvas(_ id: CanvasID? = nil) {
        let id = id ?? canvasID
        // What's being typed goes with its canvas, and comes back with it on undo.
        if id == canvasID, mode == .edit { commitEdit() }
        guard store.model.canvases.count > 1 else {
            showToast(Loc.t("A document keeps at least one canvas"))
            return
        }
        let order = store.model.canvasOrder
        let next =
            order.firstIndex(of: id).flatMap { i in i + 1 < order.count ? order[i + 1] : i > 0 ? order[i - 1] : nil }
            ?? order.first!
        commitDocument(Loc.t("Delete Canvas"), focus: next) { d in
            d.canvases[id] = nil
            d.canvasOrder.removeAll { $0 == id }
        }
        if canvasID != next, store.canvas(canvasID) == nil { switchCanvas(to: next) }
    }

    public func copyCanvas() {
        let pb = pasteboard
        pb.clearContents()
        pb.setData(CanonicalJSON.data(canvas.json), forType: .nexusCanvas)
        pb.setString(MarkdownFormat.export(canvas), forType: .string)
        showToast(Loc.t("Canvas copied"))
    }

    public var canPasteCanvas: Bool { pasteboard.data(forType: .nexusCanvas) != nil }

    public func pasteCanvas() {
        guard let data = pasteboard.data(forType: .nexusCanvas), let v = try? CanonicalJSON.parse(data),
            let c = try? Canvas(json: v, path: "clipboard")
        else { return }
        // Whole, as an import is: it becomes a canvas of its own, joined to nothing here (D914).
        do {
            try LongestChain.check(c, name: "Clipboard")
        } catch {
            showToast(String(describing: error))
            return
        }
        var target = CanvasID("")
        let added = commitDocument(Loc.t("Paste Canvas"), focus: canvasID) { d in
            target = d.add([c], after: d.canvasOrder.firstIndex(of: canvasID))[0]
        }
        guard added != nil else { return }
        switchCanvas(to: target)
    }

    /// Save canvas as document…: a one-canvas document (the app shows the save panel).
    public func saveCanvasAsDocument() {
        var doc = DocumentModel(canvases: [canvas], theme: store.model.theme)
        // A canvas of a document kept on this device stays on it in its own document.
        // While it isn't known whether it's locked, that counts as locked here too (D878).
        doc.aiLocalOnly = store.ai.locksCloud
        doc.aiLockReason = store.model.aiLocalOnly ? store.model.aiLockReason : AILockReason.sessionUnknown.rawValue
        let used = Set(
            canvas.nodes.values.flatMap { n in
                [n.image?.asset, n.sticker?.asset, n.audio?.asset].compactMap { $0 } + n.attachments.map(\.asset)
            })
        doc.assets = store.model.assets.filter { used.contains($0.key) }
        onSaveDocument?(doc, exportFileName)
    }

    // MARK: Import report (artboard 33)

    public func showImportReport(_ r: ImportReport) { importReport = r }
    public func closeImportReport() { importReport = nil }
}

// MARK: Remembered settings

extension ExportState {
    static let defaultsKey = "export.lastSettings"
    static func lastFormat(in store: UserDefaults) -> ExportFormat {
        ExportFormat(rawValue: store.string(forKey: "export.lastFormat") ?? "") ?? .png
    }

    /// The last settings used for `format` (artboard 30: "remembered per format").
    @MainActor static func remembered(
        _ format: ExportFormat, keeping current: ExportState? = nil, prefs: Preferences = .shared
    ) -> ExportState {
        var s = current ?? ExportState()
        s.format = format
        // Settings › Export are the defaults until a format remembers its own.
        s.image.scale = Double(prefs.string("export.scale")) ?? 2
        s.image.background = ImageExporter.Background(rawValue: prefs.string("export.background")) ?? .theme
        s.image.padding = prefs.number("export.padding")
        s.image.frame = prefs.string("export.frame")
        s.image.aspect = prefs.string("export.aspect")
        s.image.mat = RGBA(hex: prefs.string("export.matColor"))
        s.image.displayP3 = prefs.string("export.colorProfile") == "displayP3"
        s.markdown.headings = prefs.string("export.markdown") != "bullets"
        s.markdown.notes = prefs.bool("export.markdownNotes")
        s.markdown.mermaidBlock = prefs.bool("export.markdownMermaid")
        let flavour = prefs.string("export.flavour")
        s.mermaid = flavour == "auto" ? nil : MermaidFormat.Flavour(rawValue: flavour)
        s.prettyJSON = prefs.string("export.json") != "compact"
        s.split = prefs.bool("export.split")
        let masking = prefs.string("export.masking")
        s.mask = masking == "always" || (masking == "ask" && (current?.mask ?? false))
        s.askMask = masking == "ask"
        let d = prefs.defaults.dictionary(forKey: "\(defaultsKey).\(format.rawValue)") ?? [:]
        if let v = d["scope"] as? String, let sc = ImageExporter.Scope(rawValue: v), sc != .zone { s.image.scope = sc }
        if let v = d["scale"] as? Double { s.image.scale = v }
        if let v = d["background"] as? String, let b = ImageExporter.Background(rawValue: v) { s.image.background = b }
        if let v = d["padding"] as? Double { s.image.padding = v }
        s.image.theme = d["theme"] as? String
        if let v = d["quality"] as? Double { s.jpegQuality = v }
        if let v = d["outline"] as? Bool { s.svg.outlineText = v }
        if let v = d["metadata"] as? Bool { s.svg.metadata = v }
        if let v = d["flavour"] as? String { s.mermaid = MermaidFormat.Flavour(rawValue: v) }
        if let v = d["headings"] as? Bool { s.markdown.headings = v }
        if let v = d["notes"] as? Bool { s.markdown.notes = v }
        if let v = d["comments"] as? Bool { s.markdown.comments = v }
        if let v = d["mermaidBlock"] as? Bool { s.markdown.mermaidBlock = v }
        if let v = d["yaml"] as? Bool { s.yaml = v }
        if let v = d["pretty"] as? Bool { s.prettyJSON = v }
        if let v = d["pdfScope"] as? String { s.pdfScope = v }
        if let v = d["ganttScale"] as? Double { s.gantt.scale = v }
        if let v = d["ganttSelection"] as? Bool { s.gantt.selectionOnly = v }
        if let v = d["ganttPaper"] as? String { s.gantt.paper = v }
        if let v = d["xmind8"] as? Bool { s.xmind8 = v }
        if let v = d["htmlDocument"] as? Bool { s.html.document = v }
        if let v = d["htmlNotes"] as? Bool { s.html.notes = v }
        if let v = d["htmlComments"] as? Bool { s.html.comments = v }
        if let v = d["htmlAttachments"] as? Bool { s.html.attachments = v }
        if let v = d["htmlExpanded"] as? Bool { s.html.expanded = v }
        return s
    }

    /// Per-format choices live beside the preferences, so tests stay isolated.
    func remember(in store: UserDefaults) {
        var d: [String: Any] = [
            // Zone scope belongs to one Export Zone…, so it isn't remembered.
            "scope": image.scope == .zone ? "canvas" : image.scope.rawValue, "scale": image.scale,
            "background": image.background.rawValue,
            "padding": image.padding, "quality": jpegQuality, "outline": svg.outlineText, "metadata": svg.metadata,
            "headings": markdown.headings, "notes": markdown.notes, "comments": markdown.comments,
            "mermaidBlock": markdown.mermaidBlock, "yaml": yaml,
            "pretty": prettyJSON, "pdfScope": pdfScope, "ganttScale": gantt.scale,
            "ganttSelection": gantt.selectionOnly, "ganttPaper": gantt.paper, "xmind8": xmind8,
            "htmlDocument": html.document, "htmlNotes": html.notes, "htmlComments": html.comments,
            "htmlAttachments": html.attachments, "htmlExpanded": html.expanded,
        ]
        if let t = image.theme { d["theme"] = t }
        if let f = mermaid { d["flavour"] = f.rawValue }
        store.set(d, forKey: "\(Self.defaultsKey).\(format.rawValue)")
        store.set(format.rawValue, forKey: "export.lastFormat")
    }
}
