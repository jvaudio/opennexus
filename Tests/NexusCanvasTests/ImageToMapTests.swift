import AppKit
import CoreML
import Foundation
import ImageIO
import Testing
import Vision
import VisionProbe

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusInterchange
@testable import NexusScene

/// M12: an image's map lands in the open document as one undo step.
@MainActor
@Suite(.serialized) struct ImageToMapTests {
    nonisolated static func imported() -> Imported {
        let image = RecognisedImage(
            width: 600, height: 300,
            boxes: [
                TextBox("Project Plan", x: 40, y: 20, width: 300, height: 32),
                TextBox("Goals", x: 40, y: 80, width: 70, height: 16),
                TextBox("• Ship v1", x: 64, y: 104, width: 120, height: 16),
                TextBox("Risks", x: 40, y: 136, width: 60, height: 16),
            ])
        return ImageOutline.build(image, title: "plan").imported(source: "plan.png")
    }

    func harness(_ model: DocumentModel) -> CanvasHarness {
        let h = CanvasHarness(model: model)
        h.controller.pasteboard = MemoryPasteboard()
        return h
    }

    @Test func fillsAnUntouchedCanvasInPlace() {
        let h = harness(.blank())
        let style = h.canvas.style
        h.controller.addImageCanvas(Self.imported())
        #expect(h.store.model.canvasOrder.count == 1)
        #expect(h.canvas.nodes[h.canvas.root]?.text == "Project Plan" && h.canvas.nodes.count == 4)
        #expect(h.canvas.style == style, "the canvas keeps the look chosen for it")
        #expect(h.controller.importReport?.format == "Image")
        #expect(h.undo.stack.undoStack.count == 1)
        h.undo.undo(h.store)
        #expect(h.canvas.nodes.count == 1)
    }

    /// M19: a PDF's pages land together, the first filling an untouched canvas, as one undo.
    @Test func everyPageLandsAsOneUndo() {
        let h = harness(.blank())
        let pages = ["Kickoff", "Timeline"].enumerated().map { i, title in
            RecognisedImage(
                width: 600, height: 800,
                boxes: [
                    TextBox(title, x: 40, y: 60, width: 200, height: 40),
                    TextBox("• One", x: 60, y: 140, width: 80, height: 16),
                ], page: i + 1, pages: 2)
        }
        h.controller.addImageCanvas(ImageOutline.build(pages: pages, title: "deck").imported(source: "deck.pdf"))
        #expect(h.store.model.canvasOrder.count == 2)
        #expect(h.store.model.orderedCanvases.map(\.title) == ["Kickoff", "Timeline"])
        #expect(h.controller.canvasID == h.store.model.canvasOrder[0])
        #expect(h.undo.stack.undoStack.count == 1)
        h.undo.undo(h.store)
        #expect(h.store.model.canvasOrder.count == 1 && h.canvas.nodes.count == 1)
    }

    @Test func addsACanvasNextToAMap() {
        let h = harness(launchPlanDocument())
        let first = h.controller.canvasID
        h.controller.addImageCanvas(Self.imported())
        #expect(h.store.model.canvasOrder.count == 2 && h.controller.canvasID != first)
        #expect(h.canvas.nodes[h.canvas.root]?.text == "Project Plan")
        #expect(h.undo.stack.undoStack.count == 1)
        h.undo.undo(h.store)
        #expect(h.store.model.canvasOrder == [first])
    }

    /// The map was still empty when the picture was asked for, and its topic was edited while the picture was
    /// read: it isn't untouched any more, whichever canvas is shown by then. The picture's map comes after it.
    @Test(arguments: [true, false]) func anEditMadeWhileThePictureIsReadStays(_ leaves: Bool) async {
        let h = harness(.blank())
        let c = h.controller
        let asked = c.canvasID
        c.mediaAI.readImage = { _, _, _, _, _ in
            await MainActor.run {
                c.perform("Edit") { e in e.update(e.canvas.root) { $0.text = "Typed meanwhile" } }
                if leaves { c.addCanvas(NexusCore.Canvas(id: "c2", title: "Two", rootText: "Two")) }
            }
            return Self.imported()
        }
        await c.importImage(Data(), name: "Plan.png").value
        let kept = h.store.model.canvases[asked]
        #expect(kept?.nodes.count == 1 && kept.flatMap { $0.nodes[$0.root]?.text } == "Typed meanwhile")
        #expect(h.store.model.canvasOrder.count == (leaves ? 3 : 2))
        #expect(h.store.model.canvasOrder.firstIndex(of: c.canvasID) == 1)
        #expect(h.canvas.nodes[h.canvas.root]?.text == "Project Plan")
    }

    /// M19: the merge sheet reads a picture off the main thread. Its row shows progress at
    /// once, Merge waits for it, and removing the row stops the reading. Real Vision, so in
    /// ci.yml's "Vision tests" step (D752): CI run 51468934530 failed here in the parallel one, its
    /// row gone after the reading.
    @Test(.enabled(if: VisionProbe.passed, Comment(rawValue: VisionProbe.comment)))
    func mergeSheetReadsPicturesInTheBackground() async throws {
        let h = harness(launchPlanDocument())
        var o = ImageExporter.Options()
        o.scale = 2
        let png = ImageExporter.png(try #require(ImageExporter.image(launchPlanDocument(), canvas: "c1", o)))
        let dir = FileManager.default.temporaryDirectory.appending(path: "merge-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "plan.png")
        try png.write(to: url)

        h.controller.openMerge()
        let removed = h.controller.addMergeSource(url)
        h.controller.removeMergeSource("plan.png")
        await removed?.value
        #expect(h.controller.mergeState?.sources.isEmpty == true, "a removed picture doesn't come back")

        let task = try #require(h.controller.addMergeSource(url))
        let row = try #require(h.controller.mergeState?.sources.first)
        #expect(row.progress == 0 && row.kind == "IM" && h.controller.mergeState?.reading == true)
        h.controller.applyMerge()
        #expect(h.controller.mergeState != nil, "Merge waits for the reading")
        await task.value
        // Merge has no import report to show a fallback in, so Vision is asked (D752).
        #expect(VisionProbe.failed(in: nil) == nil, "\(VisionProbe.broke)")
        let read = try #require(
            h.controller.mergeState?.sources.first, "the reading failed: \(h.controller.toast?.text ?? "no message")")
        #expect(read.progress == nil && read.canvases.count == 1 && read.canvases[0].nodes.count == 16)
        h.controller.applyMerge()
        #expect(h.store.model.canvasOrder.count == 3, "the picture's canvas and the map of content")
    }

    /// Waits (up to two seconds) for the main actor to catch up with the reading.
    func settle(_ ready: () -> Bool) async {
        for _ in 0..<200 where !ready() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    /// A three-page PDF, one title and one point a page: Kickoff, Timeline, Budget.
    static func deck() throws -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 500, height: 300)
        let pdf = try #require(CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil))
        for title in ["Kickoff", "Timeline", "Budget"] {
            pdf.beginPDFPage(nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: pdf, flipped: false)
            NSAttributedString(string: title, attributes: [.font: NSFont.boldSystemFont(ofSize: 40)])
                .draw(at: CGPoint(x: 30, y: 200))
            NSAttributedString(string: "First point", attributes: [.font: NSFont.systemFont(ofSize: 22)])
                .draw(at: CGPoint(x: 70, y: 130))
            NSGraphicsContext.restoreGraphicsState()
            pdf.endPDFPage()
        }
        pdf.closePDF()
        return data as Data
    }

    /// Steps of an import as they come, with the time since the first, from any thread.
    nonisolated final class Steps: @unchecked Sendable {
        let lock = NSLock()
        let start = SuspendingClock.now
        private var steps: [String] = []
        func note(_ step: String) {
            let ms = Int(start.duration(to: .now) / .milliseconds(1))
            lock.withLock { steps.append("\(step) at \(ms) ms") }
        }
        var log: [String] { lock.withLock { steps } }
    }

    /// A canvas's topics on one line, children in brackets.
    nonisolated static func outline(_ c: Canvas, _ id: NodeID) -> String {
        let children = (c.nodes[id]?.children ?? []).map { outline(c, $0) }
        return (c.nodes[id]?.text ?? "?") + (children.isEmpty ? "" : " [" + children.joined(separator: "; ") + "]")
    }

    /// The deck's page `i` as Vision reads it, without Vision: its title and its point.
    nonisolated static func deckPage(_ image: CGImage, _ i: Int) -> RecognisedImage {
        RecognisedImage(
            width: 600, height: 800,
            boxes: [
                TextBox(["Kickoff", "Timeline", "Budget"][i], x: 40, y: 60, width: 200, height: 40),
                TextBox("• First point", x: 60, y: 140, width: 140, height: 16),
            ])
    }

    /// An import run to its end: the outcome said plainly (the error, or each canvas's
    /// topics), the totals the window was asked for at, what it showed when the import
    /// ended, and the canvases' titles.
    struct Run {
        var outcome = "no outcome"
        var totals: [Int] = []
        var shown: (done: Int, total: Int, fraction: Double) = (0, 0, 0)
        var titles: [String] = []
        /// The report's "Approximated" lines: one when the fast recogniser had to read (D733).
        var approximated: [String] = []
    }

    static func run(_ progress: ImageImportProgress, _ data: Data) async -> Run {
        var run = Run()
        progress.onShow = { run.totals.append(progress.total) }
        await progress.start(data, refine: false) { outcome in
            switch outcome {
            case .imported(let im):
                run.titles = im.canvases.map(\.title)
                run.approximated = im.report.approximationLines
                run.outcome = "imported " + im.canvases.map { outline($0, $0.root) }.joined(separator: " | ")
            case .failed(let error): run.outcome = "failed: \(error)"
            case .cancelled: run.outcome = "cancelled"
            }
            // `start` shows each page's report before it gives the outcome, so this is what
            // the window shows as the import ends; nothing to wait for.
            run.shown = (progress.done, progress.total, progress.fraction)
        }.value
        return run
    }

    /// What Vision makes of `pdf` now: the import's reading again, then the first page with
    /// the fast recogniser and with the accurate one on the CPU, each with its error in full.
    static func visionNow(_ pdf: Data) -> String {
        var lines: [String] = []
        do {
            let pages = try ImageText.recognize(pdf, name: "deck.pdf")
            let text = pages.map { $0.boxes.map(\.text).joined(separator: " / ") }
            lines.append("read again: " + text.joined(separator: "; "))
        } catch {
            lines.append("read again: \(error)")
        }
        guard let doc = CGPDFDocument(CGDataProvider(data: pdf as CFData)!), let page = doc.page(at: 1),
            let ctx = CGContext(
                data: nil, width: 1000, height: 600, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return lines.joined(separator: "\n") }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 1000, height: 600))
        ctx.scaleBy(x: 2, y: 2)
        ctx.drawPDFPage(page)
        guard let image = ctx.makeImage() else { return lines.joined(separator: "\n") }
        func read(_ label: String, _ configure: (VNRecognizeTextRequest) -> Void) {
            let request = ImageText.textRequest()
            configure(request)
            do {
                try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
                let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
                lines.append("\(label): \(text)")
            } catch {
                let e = error as NSError
                lines.append("\(label): \(e.domain) \(e.code) \(e.userInfo)")
            }
        }
        read("page 1, fast") { $0.recognitionLevel = .fast }
        read("page 1, accurate on the CPU") { r in
            let devices = (try? r.supportedComputeStageDevices)?[.main] ?? []
            if let cpu = devices.first(where: { if case .cpu = $0 { true } else { false } }) {
                r.setComputeDevice(cpu, for: .main)
            }
        }
        return lines.joined(separator: "\n")
    }

    /// M29: File › Import… of a long PDF shows the page being read, and Cancel stops the
    /// reading with nothing opened.
    @Test func fileImportShowsPagesAndCancels() async throws {
        let progress = ImageImportProgress(name: "report.pdf") { _, _, _, report in
            report(.pages(0, 4))
            report(.pages(1, 4))
            while true { try await Task.sleep(for: .seconds(30)) }
        }
        var windows = 0
        progress.onShow = { windows += 1 }
        var outcomes: [String] = []
        #expect(progress.detail == "Reading the text in the image…" && progress.fraction == 0)
        let task = progress.start(Data(), refine: false) { outcome in
            switch outcome {
            case .imported: outcomes.append("imported")
            case .failed: outcomes.append("failed")
            case .cancelled: outcomes.append("cancelled")
            }
        }
        await settle { progress.done == 1 }
        #expect(progress.total == 4 && progress.done == 1 && progress.fraction == 0.25)
        #expect(progress.detail == "Reading page 2 of 4…", "the page being read, as in the merge sheet")
        #expect(windows == 1, "the window is asked for once, when the pages are known")
        progress.cancel()
        await task.value
        #expect(outcomes == ["cancelled"] && progress.cancelled && progress.finished)
        progress.cancel()
        #expect(outcomes == ["cancelled"], "the outcome comes once")
    }

    /// M29: a single picture read at once asks for no window, and a failure is reported,
    /// not cancelled.
    @Test func fileImportOfOnePictureNeedsNoWindow() async throws {
        let one = ImageImportProgress(name: "plan.png") { _, _, _, report in
            report(.pages(0, 1))
            report(.pages(1, 1))
            return Self.imported()
        }
        var windows = 0
        one.onShow = { windows += 1 }
        var canvases = 0
        await one.start(Data(), refine: false) { outcome in
            if case .imported(let im) = outcome { canvases = im.canvases.count }
        }.value
        #expect(canvases == 1 && windows == 0 && !one.cancelled)

        let broken = ImageImportProgress(name: "broken.pdf") { _, name, _, _ in
            throw ImportError.invalid(name, "no pages")
        }
        var failed = false
        await broken.start(Data(), refine: false) { outcome in
            if case .failed = outcome { failed = true }
        }.value
        #expect(failed)
    }

    /// M36 (D272): a single picture still importing after `showAfter` (the model grouping a
    /// plain list can take 30 s) asks for the window once, with no share to show, then says
    /// "Grouping…"; Cancel abandons it.
    @Test func slowPictureShowsTheWindowWhileGrouping() async throws {
        let slow = ImageImportProgress(name: "notes.png") { _, _, _, report in
            report(.pages(0, 1))
            report(.pages(1, 1))
            report(.grouping)
            while true { try await Task.sleep(for: .seconds(30)) }
        }
        slow.showAfter = .milliseconds(50)
        var windows = 0
        slow.onShow = { windows += 1 }
        var outcomes: [String] = []
        #expect(slow.indeterminate, "nothing to count before the picture is opened")
        let task = slow.start(Data(), refine: true) { outcome in
            if case .cancelled = outcome { outcomes.append("cancelled") }
        }
        await settle { windows == 1 && slow.grouping }
        #expect(windows == 1 && slow.grouping && slow.indeterminate)
        #expect(slow.detail == "Grouping…" && slow.total == 1 && slow.done == 1)
        try await Task.sleep(for: .milliseconds(100), clock: .suspending)
        #expect(windows == 1, "the window is asked for once")
        slow.cancel()
        await task.value
        #expect(outcomes == ["cancelled"] && slow.finished)

        // Read before `showAfter`, a picture opens with no window, as before.
        let quick = ImageImportProgress(name: "plan.png") { _, _, _, report in
            report(.pages(1, 1))
            return Self.imported()
        }
        var quickWindows = 0
        quick.onShow = { quickWindows += 1 }
        await quick.start(Data(), refine: false) { _ in }.value
        try await Task.sleep(for: .milliseconds(700), clock: .suspending)
        #expect(quickWindows == 0)
    }

    /// M29: File › Import… of a three-page PDF, by the app's reading path with each page's
    /// text given in place of Vision's (OPN-296): the page count arrives before the first
    /// page, the window is asked for, it shows every page read when the import ends, and
    /// every page becomes a canvas. Cancelled as soon as the window would show, the reading
    /// stops between pages. `fileImportReadsAPDFWithVision` is the same with Vision.
    @Test func fileImportReadsEveryPageWithProgress() async throws {
        let data = try Self.deck()
        let steps = Steps()
        let progress = ImageImportProgress(name: "deck.pdf") { data, name, refine, report in
            try await ImageToMap.importImage(
                data, name: name, refine: refine,
                progress: { done, total in
                    steps.note("page \(done) of \(total)")
                    report(.pages(done, total))
                }, grouping: { report(.grouping) }, page: Self.deckPage)
        }
        let got = await Self.run(progress, data)
        let story = "\(got.outcome); \(steps.log.joined(separator: ", "))"
        #expect(got.totals == [3], "the window is asked for before the first page is read")
        #expect(got.shown.done == 3 && got.shown.total == 3 && got.shown.fraction == 1, "\(story)")
        #expect(got.titles == ["Kickoff", "Timeline", "Budget"], "\(story)")

        final class Pages: @unchecked Sendable {
            let lock = NSLock()
            var read: [Int] = []
        }
        let pages = Pages()
        let stopped = ImageImportProgress(name: "deck.pdf") { data, name, refine, report in
            // Announce the pages, then wait for the cancel before reading any. The sleep ends
            // when the cancel comes, however long the main actor takes to send it (under the
            // parallel run that was once more than the five seconds this used to poll for);
            // two minutes only stops a hang if it never does.
            report(.pages(0, 3))
            try? await Task.sleep(for: .seconds(120), clock: .suspending)
            return try await ImageToMap.importImage(
                data, name: name, refine: refine,
                progress: { done, total in
                    pages.lock.withLock { pages.read.append(done) }
                    report(.pages(done, total))
                }, page: Self.deckPage)
        }
        stopped.onShow = { stopped.cancel() }
        var cancelled = false
        await stopped.start(data, refine: false) { outcome in
            if case .cancelled = outcome { cancelled = true }
        }.value
        #expect(cancelled)
        #expect(stopped.cancelled)
        #expect(pages.lock.withLock { pages.read.last ?? 0 } < 3, "the reader stops between pages: \(pages.read)")
    }

    /// OPN-331: every step a reader reports is shown before the outcome comes, whichever
    /// thread it reports from: here the main actor's own, which hands over without a pause.
    @Test func everyStepShowsBeforeTheOutcome() async {
        let progress = ImageImportProgress(name: "deck.pdf") { @MainActor _, _, _, report in
            for i in 0...20 { report(.pages(i, 20)) }
            report(.grouping)
            return Self.imported()
        }
        var shown: (done: Int, total: Int, grouping: Bool) = (0, 0, false)
        await progress.start(Data(), refine: false) { _ in
            shown = (progress.done, progress.total, progress.grouping)
        }.value
        #expect(shown.done == 20 && shown.total == 20 && shown.grouping)
    }

    /// D733: the app's import with an accurate recogniser that fails says in its report that
    /// the fast one read the text; when both fail, the error says what to do.
    @Test func fileImportFallsBackToTheFastRecogniser() async throws {
        struct Broken: Error {}
        func run(fastWorks: Bool) async throws -> ImageImportProgress.Outcome? {
            let progress = ImageImportProgress(name: "deck.pdf") { data, name, refine, report in
                try await ImageToMap.importImage(
                    data, name: name, refine: refine, progress: { report(.pages($0, $1)) },
                    recognise: { _, recogniser in
                        guard recogniser == .fast, fastWorks else { throw Broken() }
                        return [
                            ImageText.Line("Kickoff", box: CGRect(x: 0.1, y: 0.7, width: 0.5, height: 0.14)),
                            ImageText.Line("First point", box: CGRect(x: 0.2, y: 0.5, width: 0.4, height: 0.07)),
                        ]
                    })
            }
            var outcome: ImageImportProgress.Outcome?
            await progress.start(try Self.deck(), refine: false) { outcome = $0 }.value
            return outcome
        }
        let read = try await run(fastWorks: true)
        if case .imported(let im) = read {
            #expect(im.canvases.map(\.title) == ["Kickoff", "Kickoff", "Kickoff"])
            #expect(
                im.report.approximationLines == [
                    "Text on pages 1–3 read with the faster recogniser, which can be rougher"
                ])
        } else {
            Issue.record("\(String(describing: read))")
        }
        let failed = try await run(fastWorks: false)
        if case .failed(let error) = failed {
            #expect("\(error)".hasSuffix("Quit and reopen OpenNexus, then try again."), "\(error)")
        } else {
            Issue.record("\(String(describing: failed))")
        }
    }

    /// M29: the real path, the app's reader with Vision on the three-page PDF: every page is
    /// read, in order, with its progress. When Vision fails it says how, and what Vision
    /// says now. In ci.yml's "Vision tests" step (OPN-296, D752): late in the parallel run on the CI Mac,
    /// Vision's text recognition stopped working for the rest of the test process
    /// (TextRecognition.CRImageReaderError 1 on every request), and this test, the last to
    /// use it, was the one that met it; alone it passed 201 times out of 201.
    @Test(.enabled(if: VisionProbe.passed, Comment(rawValue: VisionProbe.comment)))
    func fileImportReadsAPDFWithVision() async throws {
        let data = try Self.deck()
        let got = await Self.run(ImageImportProgress(name: "deck.pdf"), data)
        #expect(
            VisionProbe.failed(in: got.titles.isEmpty ? nil : got.approximated) == nil, "\(VisionProbe.broke)")
        #expect(got.totals == [3], "the window is asked for before the first page is read")
        #expect(got.shown.done == 3 && got.shown.total == 3 && got.shown.fraction == 1, "\(got.outcome)")
        #expect(got.titles == ["Kickoff", "Timeline", "Budget"], "\(got.outcome)")
        #expect(got.approximated.isEmpty, "Vision's accurate recogniser failed; the fast one read this")
        if got.titles != ["Kickoff", "Timeline", "Budget"] || !got.approximated.isEmpty {
            print("fileImportReadsAPDFWithVision: \(got.outcome)\n" + Self.visionNow(data))
        }
    }

    @Test func readsPicturesFromThePasteboard() throws {
        let h = harness(.blank())
        #expect(ImageToMap.image(on: h.controller.pasteboard) == nil)
        let rep = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let tiff = try #require(rep.representation(using: .tiff, properties: [:]))
        let pb = h.controller.pasteboard
        pb.clearContents()
        pb.setData(tiff, forType: .tiff)
        let found = try #require(ImageToMap.image(on: pb))
        #expect(found.name.hasSuffix(".png") && NSBitmapImageRep(data: found.data)?.pixelsWide == 4)
        #expect(ImageToMap.isImage(name: "Screenshot 2026-10-20.HEIC") && ImageToMap.isImage(name: "poster.pdf"))
        #expect(!ImageToMap.isImage(name: "notes.md"))
    }
}

/// Round trip: a map OpenNexus draws, read back from its PNG with real Vision. In ci.yml's
/// "Vision tests" step, while Vision's accurate recogniser works (D752).
@MainActor
@Suite struct ImageRoundTripTests {
    func outline(_ c: Canvas, _ id: NodeID, _ depth: Int = 0) -> String {
        String(repeating: "  ", count: depth) + (c.nodes[id]?.text ?? "") + "\n"
            + (c.nodes[id]?.children ?? []).map { outline(c, $0, depth + 1) }.joined()
    }

    @Test(
        .enabled(if: VisionProbe.passed, Comment(rawValue: VisionProbe.comment)),
        arguments: [
            LayoutStructure.mindmapBalanced, .mindmapRight, .mindmapLeft, .logicRight, .logicLeft, .orgDown,
            .treeIndented, .treeDown, .timelineHorizontal, .braceRight,
        ])
    func exportedMapReadsBack(_ structure: LayoutStructure) throws {
        for doc in [launchPlanDocument(), offsiteDocument()] { try roundTrip(doc, structure) }
    }

    /// M19: a fishbone (Ishikawa) diagram reads back as one, head on either side: the
    /// categories at the ends of the bones, nearest the head first, with their causes.
    @Test(
        .enabled(if: VisionProbe.passed, Comment(rawValue: VisionProbe.comment)),
        arguments: [LayoutStructure.fishboneLeft, .fishboneRight])
    func exportedFishboneReadsBack(_ structure: LayoutStructure) throws {
        let template = try #require(StarterLibrary.starter("fishbone")).document()
        for doc in [launchPlanDocument(), template] {
            var m = doc
            m.canvases["c1"]!.type = .fishbone
            let c = try roundTrip(m, structure)
            #expect(c.type == .fishbone && c.layout.structure == structure, "\(structure.rawValue)")
        }
    }

    /// M30: OpenNexus's own fishbone with sub-causes (one with a sub-cause of its own) on
    /// upper and lower bones reads back exact, now that the layout makes room for them.
    @Test(
        .enabled(if: VisionProbe.passed, Comment(rawValue: VisionProbe.comment)),
        arguments: [LayoutStructure.fishboneLeft, .fishboneRight])
    func exportedFishboneWithSubCausesReadsBack(_ structure: LayoutStructure) throws {
        let c = try roundTrip(fishboneSubCausesDocument(), structure)
        #expect(c.type == .fishbone && c.layout.structure == structure, "\(structure.rawValue)")
    }

    /// M36: a sub-cause that wraps onto a second line starting with a capital reads back
    /// as one sub-cause, on an upper bone and a lower one.
    @Test(
        .enabled(if: VisionProbe.passed, Comment(rawValue: VisionProbe.comment)),
        arguments: [LayoutStructure.fishboneLeft, .fishboneRight])
    func exportedFishboneWithWrappedSubCausesReadsBack(_ structure: LayoutStructure) throws {
        let c = try roundTrip(fishboneSubCausesDocument(wrapped: true), structure)
        #expect(c.type == .fishbone && c.layout.structure == structure, "\(structure.rawValue)")
    }

    @discardableResult func roundTrip(_ doc: DocumentModel, _ structure: LayoutStructure) throws -> Canvas {
        var m = doc
        m.canvases["c1"]!.layout.structure = structure
        var o = ImageExporter.Options()
        o.scale = 2
        let png = ImageExporter.png(try #require(ImageExporter.image(m, canvas: "c1", o)))
        if let dir = ProcessInfo.processInfo.environment["NEXUS_SNAPSHOT_DIR"] {
            let first = m.canvases["c1"]!.nodes[m.canvases["c1"]!.root]?.text ?? "map"
            try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(first)-\(structure.rawValue).png"))
        }
        let im = try Interchange.importFile(name: "launch.png", data: png)
        #expect(VisionProbe.failed(in: im.report.approximationLines) == nil, "\(VisionProbe.broke)")
        #expect(im.report.approximationLines.isEmpty, "Vision's accurate recogniser failed; the fast one read this")
        let c = im.canvases[0]
        #expect(outline(c, c.root) == outline(m.canvases["c1"]!, m.canvases["c1"]!.root), "\(structure.rawValue)")
        if outline(c, c.root) != outline(m.canvases["c1"]!, m.canvases["c1"]!.root) {
            print("Vision read \(structure.rawValue):\n" + Self.visionLines(png))
        }
        #expect(im.report.format == "Image")
        return c
    }

    /// What Vision reads in `png` as the importer asks it to, a line at a time: the text,
    /// its box, and each word's box, in pixels. Printed when a round trip fails, since CI's
    /// second Mac reads some pictures differently from this one (D483).
    static func visionLines(_ png: Data) -> String {
        guard let src = CGImageSourceCreateWithData(png as CFData, nil),
            let image = CGImageSourceCreateImageAtIndex(src, 0, nil)
        else { return "" }
        let request = VNRecognizeTextRequest()
        request.revision = VNRecognizeTextRequestRevision3
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        let (w, h) = (Double(image.width), Double(image.height))
        func px(_ r: CGRect) -> String {
            "x \(Int(r.minX * w))...\(Int(r.maxX * w)) y \(Int((1 - r.maxY) * h))...\(Int((1 - r.minY) * h))"
        }
        return (request.results ?? []).compactMap { obs -> String? in
            guard let best = obs.topCandidates(1).first else { return nil }
            let words = best.string.split(separator: " ").map { word in
                let box = try? best.boundingBox(for: word.startIndex..<word.endIndex)
                return "\(word) " + (box.map { px($0.boundingBox) } ?? "?")
            }
            return "\(best.string) | \(px(obs.boundingBox)) | " + words.joined(separator: "; ")
        }.joined(separator: "\n")
    }
}

/// A fishbone whose causes have sub-causes, on upper and lower bones. `wrapped` makes two
/// sub-causes long enough to wrap, each onto a second line that starts with a capital.
func fishboneSubCausesDocument(wrapped: Bool = false) -> DocumentModel {
    let title = wrapped ? "Slow releases" : "Late releases"
    var c = Canvas(id: "c1", title: title, rootText: title)
    c.type = .fishbone
    var undo = UndoStack()
    let hires = wrapped ? "New hires waiting on Laptops and Accounts" : "New hires"
    let queue = wrapped ? "Weekly sign-off by the Change Advisory Board" : "Sign-off queue"
    c.edit("Sample", undo: &undo) { e in
        let tree: [(String, [(String, [(String, [String])])])] = [
            ("People", [("Staffing", [(hires, []), ("Contractors", ["Onboarding"])]), ("Skills gaps", [])]),
            ("Process", [("Big batches", []), ("Manual approvals", [(queue, []), ("Change board", [])])]),
            ("Tools", [("Serial test runs", [("Flaky suites", [])]), ("Old scripts", [])]),
            ("Environment", [("Config drift", [("Hand edits", []), ("No audit trail", [])]), ("Noisy alerts", [])]),
        ]
        for (bone, causes) in tree {
            let b = try! e.addChild(of: e.canvas.root, text: bone)
            for (cause, subs) in causes {
                let c = try! e.addChild(of: b, text: cause)
                for (sub, deeper) in subs {
                    let s = try! e.addChild(of: c, text: sub)
                    for d in deeper { try! e.addChild(of: s, text: d) }
                }
            }
        }
    }
    return DocumentModel(canvases: [c])
}

/// A deeper map with long topics that wrap, for the round trip.
func offsiteDocument() -> DocumentModel {
    var c = Canvas(id: "c1", title: "Q4 offsite", rootText: "Q4 offsite")
    var undo = UndoStack()
    c.edit("Sample", undo: &undo) { e in
        let tree: [(String, [(String, [String])])] = [
            ("Venue", [("Book a room near the office for forty people", ["Check catering"]), ("Projector", [])]),
            ("Agenda", [("Morning", ["Strategy review", "Roadmap"]), ("Afternoon", ["Workshops"])]),
            ("Travel", [("Trains", []), ("Hotel for the team", ["Two nights"])]),
        ]
        for (m, subs) in tree {
            let id = try! e.addChild(of: e.canvas.root, text: m)
            for (s, leaves) in subs {
                let sid = try! e.addChild(of: id, text: s)
                for l in leaves { try! e.addChild(of: sid, text: l) }
            }
        }
    }
    return DocumentModel(canvases: [c])
}
