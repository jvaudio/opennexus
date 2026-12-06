import Foundation
import NexusInterchange
import NexusKeys
import NexusScene
import UniformTypeIdentifiers

/// The Xmind switcher path (OPN-4): an .xmind file opens from Home in one step and shows its
/// import report (OPN-56), and first run tells Xmind users what carries over (OPN-57).
@MainActor
public enum XmindSwitch {
    /// File › Open Xmind File… and Home's Xmind entry, on the Mac and the iPad (OPN-292).
    public static let command: CommandID = .openXmind

    /// What the Xmind picker shows: .xmind files only (Xmind 2020 or later, and XMind 8).
    public static var contentTypes: [UTType] { [UTType(filenameExtension: "xmind") ?? .data] }

    /// The picker's prompt.
    public static var pickerMessage: String { Loc.t("Choose an .xmind file from Xmind 2020 or later, or XMind 8.") }

    /// Reads each chosen file: a new document per file (`into`), or why it couldn't be read.
    /// The iPad's picker hands over security-scoped URLs: each is read inside its access.
    public static func open(
        _ urls: [URL], timeZone: TimeZone = .current, into opened: (Imported) -> Void,
        failed: (String, any Error) -> Void
    ) {
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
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

    // MARK: First run (OPN-57)

    /// The note for Xmind users: what works the same, how files open, and what differs.
    /// Keys come from the registry, so the note follows any change to them.
    public struct Note: Equatable, Sendable {
        public var keys: String
        public var files: String
        public var differs: [String]
    }

    /// Commands that keep Xmind's keys (`isXmindDefault`), as the note names them.
    public static let sameKeys: [CommandID] = [
        .addChild, .addSiblingAfter, .addSiblingBefore, .addParent, .editKeepText, .fold, .note, .boundary,
        .summary,
    ]

    public static func note(registry: CommandRegistry = .standard) -> Note {
        func key(_ id: CommandID) -> String { registry.primaryBinding(for: id, profile: .xmind)?.glyphs ?? "" }
        let same = sameKeys.map(key).filter { !$0.isEmpty }.joined(separator: " ")
        return Note(
            keys: Loc.f(
                "Your keys work the same: %@. %@ adds a child, %@ a sibling.", same, key(.addChild),
                key(.addSiblingAfter)),
            files: Loc.t("Your .xmind files open as new maps, from Xmind 2020 or later or XMind 8, with a report."),
            differs: [
                Loc.t("Sheets become canvases."),
                Loc.f("Relationships are drawn in Connect mode: %@, then a hint letter.", key(.connect)),
                Loc.f(
                    "Maps save as .nexus files as you work. To send one back, export it as .xmind (%@).",
                    key(.export)),
                Loc.t("Zones, audio notes and markers with no match here don’t import."),
            ])
    }

    /// Whether the Xmind key profile is the one in use.
    public static func usesXmindKeys(_ prefs: Preferences) -> Bool {
        KeyProfile.named(prefs.string("shortcuts.profile")).id == KeyProfile.xmind.id
    }

    /// "Use the Xmind key profile": Settings › Shortcuts › Profile, as if chosen there.
    public static func useXmindKeys(_ prefs: Preferences) {
        prefs.set("shortcuts.profile", KeyProfile.xmind.id)
    }
}

extension CanvasController {
    /// A document just made from an import: its first canvas, and the import report.
    public func presentImport(_ imported: Imported) {
        if let first = imported.document.canvasOrder.first { switchCanvas(to: first) }
        showImportReport(imported.report)
    }
}
