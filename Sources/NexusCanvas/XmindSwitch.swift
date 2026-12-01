import Foundation
import NexusInterchange
import NexusKeys
import NexusScene
import UniformTypeIdentifiers

/// The Xmind switcher path (OPN-4): an .xmind file opens from Home in one step and shows its
/// import report (OPN-56).
@MainActor
public enum XmindSwitch {
    /// File › Open Xmind File… and Home's Xmind entry.
    public static let command: CommandID = .openXmind

    /// What the Xmind picker shows: .xmind files only (Xmind 2020 or later, and XMind 8).
    public static var contentTypes: [UTType] { [UTType(filenameExtension: "xmind") ?? .data] }

    /// The picker's prompt.
    public static var pickerMessage: String { Loc.t("Choose an .xmind file from Xmind 2020 or later, or XMind 8.") }

    /// Reads each chosen file: a new document per file (`into`), or why it couldn't be read.
    public static func open(
        _ urls: [URL], timeZone: TimeZone = .current, into opened: (Imported) -> Void,
        failed: (String, any Error) -> Void
    ) {
        for url in urls {
            do {
                guard url.pathExtension.lowercased() == "xmind" else {
                    throw ImportError.unrecognised(url.lastPathComponent)
                }
                let data = try Data(contentsOf: url)
                opened(try Interchange.importFile(name: url.lastPathComponent, data: data, timeZone: timeZone))
            } catch {
                failed(url.lastPathComponent, error)
            }
        }
    }

    // MARK: The import report's lists

    /// "18 topics · 4 markers · 1 note …": what converted, everything the import counted.
    public static func converted(_ r: ImportReport) -> String {
        var parts: [String] = []
        func add(_ n: Int, _ text: (Int) -> String) { if n > 0 { parts.append(text(n)) } }
        add(r.topics) { Loc.n("%lld topic", "%lld topics", $0) }
        add(r.notes) { Loc.n("%lld note", "%lld notes", $0) }
        add(r.markers) { Loc.n("%lld marker", "%lld markers", $0) }
        add(r.labels) { Loc.n("%lld label", "%lld labels", $0) }
        add(r.links) { Loc.n("%lld link", "%lld links", $0) }
        add(r.images) { Loc.n("%lld image", "%lld images", $0) }
        add(r.attachments) { Loc.n("%lld attachment", "%lld attachments", $0) }
        add(r.relationships) { Loc.n("%lld relationship", "%lld relationships", $0) }
        add(r.boundaries) { Loc.n("%lld boundary", "%lld boundaries", $0) }
        add(r.summaries) { Loc.n("%lld summary", "%lld summaries", $0) }
        add(r.callouts) { Loc.n("%lld callout", "%lld callouts", $0) }
        add(r.tasks) { Loc.n("%lld task", "%lld tasks", $0) }
        add(r.comments) { Loc.n("%lld comment", "%lld comments", $0) }
        return parts.joined(separator: " · ")
    }
}

extension CanvasController {
    /// A document just made from an import: its first canvas, and the import report.
    public func presentImport(_ imported: Imported) {
        if let first = imported.document.canvasOrder.first { switchCanvas(to: first) }
        showImportReport(imported.report)
    }
}
