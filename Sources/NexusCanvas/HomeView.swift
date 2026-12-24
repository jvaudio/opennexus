import NexusAI
import NexusCore
import NexusFormat
import NexusInterchange
import NexusScene
import Observation
import SwiftUI

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// A recent document as Home shows it.
public struct RecentItem: Identifiable, Sendable, Equatable {
    public var url: URL
    public var title: String
    public var type: DiagramType
    public var detail: String
    public var date: Date
    /// Lower-cased text of every topic, for search.
    public var text: [String]
    public var filters: [String]
    public var id: URL { url }
}

/// Home's data (artboard 16). The app fills it from the recent documents.
@MainActor
@Observable
public final class HomeModel {
    public var recents: [RecentItem] = []
    public var role: Role = .engineer
    public var shelf: Starter.Shelf = .engineering
    public var query = ""
    public var section = "home"
    public var inboxCount = 0
    public var tourMap: URL?
    public var aiStatus: AIAvailability = .ready
    /// ⇧⌘N, File › New Document from Starter…: the Templates section's starter picker.
    public var choosingStarter = false {
        didSet { if choosingStarter { section = "templates" } }
    }

    public var onNew: (DiagramType) -> Void = { _ in }
    public var onOpen: (URL) -> Void = { _ in }
    public var onImport: () -> Void = {}
    /// Home's Xmind entry (OPN-56): a picker that shows only .xmind files; what it reads opens
    /// as a new map with its import report. Home shows the entry where the app sets this: the
    /// Mac, and the iPad and the iPhone (OPN-292), where it sits under the greeting at compact width.
    public var onOpenXmind: (() -> Void)?
    /// Files dropped on Home: maps open or import; pictures become maps.
    public var onDropFiles: ([URL]) -> Void = { _ in }
    public var onTemplate: (Starter) -> Void = { _ in }
    public var onInbox: () -> Void = {}
    public var onFilter: (URL, String) -> Void = { _, _ in }
    /// Sync libraries and each document's sync status (M45).
    @ObservationIgnored public var syncCenter: SyncCenter?
    /// iCloud documents being downloaded to open (M45).
    public var downloading: Set<URL> = []

    /// Home's Templates section: the starter picker, making documents (M40).
    @ObservationIgnored public lazy var gallery: StarterGallery = {
        let g = StarterGallery(purpose: .document, role: role)
        g.onChoose = { [weak self] s in self?.onTemplate(s) }
        return g
    }()

    public init() {}

    /// Reads each recent package's title, type, size and text (for search and the cards).
    public func load(_ urls: [URL]) {
        recents = urls.compactMap { url in
            if CloudDownload.isPending(url) {
                return RecentItem(
                    url: url, title: url.deletingPathExtension().lastPathComponent, type: .mindmap,
                    detail: Loc.t("In iCloud Drive · opening downloads it"), date: .distantPast, text: [], filters: [])
            }
            guard let doc = try? NexusPackage.read(from: url) else { return nil }
            let c = doc.orderedCanvases.first
            let type = c?.type ?? .mindmap
            let topics = doc.topicCount
            let detail: String =
                switch DiagramChrome.of(type).recentDetail {
                case .openThreats?:
                    Loc.n(
                        "Threat Model · %lld open threat", "Threat Model · %lld open threats",
                        doc.canvases.values.reduce(0) {
                            $0 + Stride.threats($1).filter { $0.status.lowercased() == "open" }.count
                        })
                case .dataFlowCanvases?:
                    Loc.n("Data Flow · %lld canvas", "Data Flow · %lld canvases", doc.canvases.count)
                case nil: "\(HomeView.typeName(type)) · \(Loc.n("%lld topic", "%lld topics", topics))"
                }
            let date =
                (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
                ?? .distantPast
            return RecentItem(
                url: url, title: url.deletingPathExtension().lastPathComponent, type: type, detail: detail, date: date,
                text: doc.canvases.values.flatMap { $0.nodes.values.map { $0.text.lowercased() } },
                filters: doc.canvases.values.flatMap { $0.filters.map(\.name) })
        }
    }

    public var locations: [URL] {
        var seen: [URL] = []
        for r in recents {
            let d = r.url.deletingLastPathComponent()
            if !seen.contains(d), !Self.isPrivate(d) { seen.append(d) }
        }
        return Array(seen.prefix(4))
    }

    /// The iPad app's own Application Support (where its Inbox lives): Files can't show it,
    /// so it isn't a location. The Mac lists every folder.
    static func isPrivate(_ folder: URL) -> Bool {
        #if os(macOS)
        false
        #else
        folder.standardizedFileURL.path.hasPrefix(URL.applicationSupportDirectory.standardizedFileURL.path)
        #endif
    }

    public var savedFilters: [(URL, String)] {
        recents.flatMap { r in r.filters.map { (r.url, $0) } }.prefix(6).map { $0 }
    }

    /// Maps and topics matching the search field.
    public var results: [(RecentItem, [String])] {
        let q = query.lowercased().trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return [] }
        return recents.compactMap { r in
            let hits = r.text.filter { $0.contains(q) }
            return r.title.lowercased().contains(q) || !hits.isEmpty ? (r, Array(hits.prefix(3))) : nil
        }
    }
}

public struct HomeView: View {
    @Bindable var model: HomeModel
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// The iPhone's layout (M47c): no sidebar; its sections are chips above the column.
    var compact: Bool { sizeClass == .compact }
    #else
    let compact = false
    #endif

    public init(model: HomeModel) { self.model = model }

    static let accent = Color(hex: "#5850EC")
    /// Home's New cards: each type with a `home` place, in its order, by its name.
    public static var newTypes: [(DiagramType, String)] { newCards(of: DiagramDescriptor.all) }

    static func newCards(of descriptors: [DiagramDescriptor]) -> [(DiagramType, String)] {
        descriptors.filter { $0.homeOrder != nil }
            .sorted { ($0.homeOrder ?? 0, $0.order) < ($1.homeOrder ?? 0, $1.order) }
            .map { ($0.type, Loc.t($0.name)) }
    }

    public static func typeName(_ t: DiagramType) -> String { Loc.t(DiagramDescriptor[t].name) }

    static func tint(_ t: DiagramType) -> Color { Color(hex: DiagramDescriptor[t].tint) }

    /// A colour for small text: on the iPad, moved toward the text colour so it keeps
    /// 4.5:1 in either appearance (D402).
    static func readable(_ c: Color) -> Color {
        #if os(macOS)
        c
        #else
        c.mix(with: .primary, by: 0.4)
        #endif
    }

    var greeting: String {
        let h = Calendar.current.component(.hour, from: Date())
        return h < 12 ? Loc.t("Good morning") : h < 18 ? Loc.t("Good afternoon") : Loc.t("Good evening")
    }

    public var body: some View {
        HStack(spacing: 0) {
            if !compact {
                sidebar
                Divider()
            }
            VStack(spacing: 0) {
                if compact { sectionChips }
                if model.section == "templates" {
                    StarterGalleryView(model: model.gallery, embedded: true)
                } else {
                    main
                }
            }
        }
        .windowMinSize(width: 1100, height: 760)
        .chromeControls()
        .background(Color.windowBackground)
        .dropDestination(for: URL.self) { urls, _ in
            model.onDropFiles(urls)
            return !urls.isEmpty
        }
        .background {
            // ⌘N a blank mind map; ⇧⌘N the starter picker.
            Button("") { model.onNew(.mindmap) }.keyboardShortcut("n", modifiers: .command).opacity(0)
            Button("") { model.choosingStarter = true }.keyboardShortcut("n", modifiers: [.command, .shift])
                .opacity(0)
        }
    }

    var main: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                header
                if !model.query.isEmpty {
                    searchResults
                } else if model.section == "recents" {
                    recents(Array(model.recents))
                } else {
                    newRow
                    if !model.recents.isEmpty { recents(Array(model.recents.prefix(4))) }
                    shelf
                    if compact { places }
                }
            }
            .padding(.horizontal, compact ? 16 : 34)
            .padding(.vertical, compact ? 16 : 26)
        }
        .accessibilityLabel(model.section == "recents" ? Loc.t("Recents") : Loc.t("Home"))
        .accessibilityIdentifier("home.content")
        .overlay(alignment: .bottomTrailing) {
            if model.tourMap != nil && model.section == "home" { emptyState.padding(compact ? 16 : 24) }
        }
    }

    // MARK: Sidebar

    var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            // The Aperture lockup (brand/BRAND.md §3), at least 96 pt wide.
            BrandLockup(height: 30).padding(.bottom, 10)
            sideItem("home", Loc.t("Home"))
            sideItem("recents", Loc.t("Recents"))
            sideItem("templates", Loc.t("Templates"))
            Button {
                model.onInbox()
            } label: {
                HStack {
                    Text("Inbox map").font(.chrome(13.5))
                    Spacer()
                    if model.inboxCount > 0 {
                        Text("\(model.inboxCount)").font(.chrome(12.5, weight: .semibold)).foregroundStyle(
                            .chromeSecondary)
                    }
                }
                .padding(.horizontal, 10).frame(minHeight: 30).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if !model.locations.isEmpty || model.syncCenter?.libraries.isEmpty == false {
                sideHeader("LOCATIONS")
                ForEach(model.syncCenter?.libraries ?? []) { lib in
                    let s = model.syncCenter?.status[lib.id] ?? .off
                    HStack(spacing: 6) {
                        Text(lib.name).font(.chrome(13.5)).lineLimit(1)
                        Spacer()
                        Text(verbatim: s.glyph).font(.chrome(12)).foregroundStyle(
                            Self.problem(s) ? .orange : .secondary)
                    }
                    .padding(.horizontal, 10).frame(height: 30, alignment: .leading)
                    .help(Loc.f("Sync library · %@", s.label))
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(Loc.f("%@, sync library, %@", lib.name, s.label))
                }
                ForEach(model.locations, id: \.self) { u in
                    Text(Self.prettyPath(u)).font(.chrome(13.5)).lineLimit(1).padding(.horizontal, 10).frame(
                        height: 30, alignment: .leading
                    )
                    .help(u.path)
                }
            }
            if !model.savedFilters.isEmpty {
                sideHeader(Loc.t("SAVED FILTERS"))
                ForEach(Array(model.savedFilters.enumerated()), id: \.offset) { _, f in
                    Button(f.1) { model.onFilter(f.0, f.1) }.buttonStyle(.plain).font(.chrome(13.5))
                        .padding(.horizontal, 10).frame(height: 30, alignment: .leading)
                }
            }
            Spacer()
            HStack(spacing: 8) {
                Circle().fill(model.aiStatus.canRun ? Color.teal : Color.orange).frame(width: 7, height: 7)
                Text(model.aiStatus.canRun ? Loc.t("On-device AI ready") : model.aiStatus.chip).font(.chrome(13))
                    .foregroundStyle(.chromeSecondary)
            }
            .padding(10)
        }
        .padding(12)
        .frame(width: .chromeWidth(230))
        .background(Color.underPageBackground.opacity(0.5))
    }

    /// The sidebar's sections on the iPhone: chips that scroll sideways when they don't fit.
    var sectionChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip(Loc.t("Home"), selected: model.section == "home") { choose("home") }
                chip(Loc.t("Recents"), selected: model.section == "recents") { choose("recents") }
                chip(Loc.t("Templates"), selected: model.section == "templates") { choose("templates") }
                chip(
                    model.inboxCount > 0 ? Loc.f("Inbox map · %lld", model.inboxCount) : Loc.t("Inbox map"),
                    selected: false
                ) { model.onInbox() }
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Loc.t("Sections"))
    }

    func chip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.chrome(13, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? Color.white : .primary)
                .padding(.horizontal, 12).frame(minHeight: 30)
                .background(Capsule().fill(selected ? Color.black : Color.secondary.opacity(0.1)))
                .touchTarget()
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    func choose(_ section: String) {
        model.section = section
        model.query = ""
        model.choosingStarter = false
    }

    /// The sidebar's sync libraries, locations, saved filters and AI status, under Home's
    /// column on the iPhone.
    @ViewBuilder var places: some View {
        let libraries = model.syncCenter?.libraries ?? []
        if !libraries.isEmpty || !model.locations.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Locations").font(.chrome(16, weight: .semibold))
                ForEach(libraries) { lib in
                    let s = model.syncCenter?.status[lib.id] ?? .off
                    Text(verbatim: "\(lib.name) \(s.glyph)").font(.chrome(13.5))
                        .accessibilityLabel(Loc.f("%@, sync library, %@", lib.name, s.label))
                }
                ForEach(model.locations, id: \.self) { u in Text(Self.prettyPath(u)).font(.chrome(13.5)) }
            }
        }
        if !model.savedFilters.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Saved filters").font(.chrome(16, weight: .semibold))
                ForEach(Array(model.savedFilters.enumerated()), id: \.offset) { _, f in
                    Button(f.1) { model.onFilter(f.0, f.1) }.linkButton().font(.chrome(13.5))
                }
            }
        }
        HStack(spacing: 8) {
            Circle().fill(model.aiStatus.canRun ? Color.teal : Color.orange).frame(width: 7, height: 7)
            Text(model.aiStatus.canRun ? Loc.t("On-device AI ready") : model.aiStatus.chip).font(.chrome(13))
                .foregroundStyle(.chromeSecondary)
        }
    }

    static func problem(_ s: SyncStatus) -> Bool {
        switch s {
        case .offline, .conflicts: true
        default: false
        }
    }

    public static func prettyPath(_ u: URL) -> String {
        let p = u.path
        if p.contains("Mobile Documents/com~apple~CloudDocs") {
            return Loc.t("iCloud Drive › ")
                + (p.components(separatedBy: "com~apple~CloudDocs/").last ?? "").replacingOccurrences(
                    of: "/", with: " › ")
        }
        #if os(macOS)
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return p.hasPrefix(home) ? "~" + p.dropFirst(home.count) : p
        #else
        // The app's own Documents folder is "On My iPad › OpenNexus" in Files ("On My
        // iPhone" on the iPhone).
        let docs = URL.documentsDirectory.path
        let root = onPhone ? Loc.t("On My iPhone › OpenNexus") : Loc.t("On My iPad › OpenNexus")
        return p.hasPrefix(docs) ? root + p.dropFirst(docs.count).replacingOccurrences(of: "/", with: " › ") : p
        #endif
    }

    func sideItem(_ id: String, _ title: String) -> some View {
        Button {
            model.section = id
            model.query = ""
            model.choosingStarter = false
        } label: {
            Text(title).font(.chrome(13.5, weight: model.section == id ? .semibold : .regular))
                .foregroundStyle(model.section == id ? Self.readable(Self.accent) : .primary)
                .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                .padding(.horizontal, 10)
                .background(
                    RoundedRectangle(cornerRadius: 8).fill(model.section == id ? Self.accent.opacity(0.12) : .clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    func sideHeader(_ t: String) -> some View {
        Text(t).font(.chrome(11.5, weight: .semibold)).foregroundStyle(.chromeSecondary).padding(.horizontal, 10)
            .padding(.top, 18).padding(.bottom, 4)
    }

    // MARK: Main column

    @ViewBuilder var header: some View {
        if compact {
            // At compact width (the iPhone, a narrow iPad window) the greeting and both buttons
            // don't fit on one line: the buttons go under it (OPN-292).
            VStack(alignment: .leading, spacing: 8) {
                headerTitle
                HStack(spacing: 20) { headerButtons }
            }
        } else {
            HStack {
                headerTitle
                Spacer()
                // The iPad's search field is the navigation bar's (`.searchable`, D404).
                #if os(macOS)
                TextField("Search maps and nodes", text: $model.query).textFieldStyle(.roundedBorder)
                    .controlSize(.large)
                    .font(.chrome(13))
                    .frame(width: 300)
                    .accessibilityLabel("Search maps and nodes")
                #endif
                headerButtons
            }
        }
    }

    var headerTitle: some View {
        Text(model.section == "recents" ? Loc.t("Recents") : greeting)
            .font(.chrome(27, weight: .bold))
    }

    /// Open Xmind File…, where the app sets `onOpenXmind` (the Mac, OPN-56; the iPad and the
    /// iPhone, OPN-292), and Import….
    @ViewBuilder var headerButtons: some View {
        if let openXmind = model.onOpenXmind {
            Button("Open Xmind File…") { openXmind() }.controlSize(.large)
                .help("Opens an .xmind file as a new map, with a report of what converted")
                .accessibilityIdentifier("home.openXmind")
        }
        Button("Import…") { model.onImport() }.controlSize(.large)
    }

    var newRow: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("New").font(.chrome(16, weight: .semibold))
                Spacer()
                if !compact {
                    keycap("⌘N")
                    Text("blank mind map ·").foregroundStyle(.chromeSecondary)
                    keycap("⇧⌘N")
                    Text("choose a starter").foregroundStyle(.chromeSecondary)
                }
            }
            .font(.chrome(12.5))
            #if os(macOS)
            HStack(spacing: 14) { newCards }
            #else
            // The iPad's column is narrower: the cards wrap rather than shrink their names. On
            // the iPhone that makes two columns (M47c).
            ColumnsLayout(minimum: 160, spacing: 14) { newCards }
            #endif
        }
    }

    @ViewBuilder var newCards: some View {
        ForEach(Array(Self.newTypes.enumerated()), id: \.offset) { i, item in
            newCard(item.0, item.1, highlighted: i == 0)
        }
        // The eighth card opens the starter picker: every type and template (M40).
        Button {
            model.choosingStarter = true
        } label: {
            cardBody(.treeTable, "More…", highlighted: false)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("More diagram types and templates")
    }

    func newCard(_ t: DiagramType, _ title: String, highlighted: Bool) -> some View {
        Button {
            model.onNew(t)
        } label: {
            cardBody(t, title, highlighted: highlighted)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Loc.f("New %@", title))
    }

    func cardBody(_ t: DiagramType, _ title: String, highlighted: Bool) -> some View {
        VStack(spacing: 10) {
            TypeGlyph(type: t, color: highlighted ? Self.accent : .primary).frame(width: 64, height: 44)
            Text(title).font(.chrome(13.5, weight: .medium))
                #if os(macOS)
            .lineLimit(1).minimumScaleFactor(0.75)
                #else
            .lineLimit(2).multilineTextAlignment(.center)
                #endif
                .padding(.horizontal, 6)
                // The button's label reads the card ("New Whiteboard"); as an element of its own
                // the name took the card's frame, and the audit measured it across the picture.
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, minHeight: 108)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.textBackground))
        .overlay(
            RoundedRectangle(cornerRadius: 14).stroke(
                highlighted ? Self.accent : Color.secondary.opacity(0.2), lineWidth: highlighted ? 2.5 : 1)
        )
        .contentShape(Rectangle())
    }

    func recents(_ items: [RecentItem]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.section == "home" { Text("Recents").font(.chrome(16, weight: .semibold)) }
            if items.isEmpty { Text("Documents you open appear here.").foregroundStyle(.chromeSecondary) }
            if compact {
                recentList(items)
            } else {
                recentGrid(items)
            }
        }
    }

    /// The iPhone's recents: a row each, the type's glyph beside the name and details.
    func recentList(_ items: [RecentItem]) -> some View {
        VStack(spacing: 8) {
            ForEach(items) { r in
                Button {
                    model.onOpen(r.url)
                } label: {
                    HStack(spacing: 12) {
                        TypeGlyph(type: r.type, color: Self.tint(r.type)).frame(width: 44, height: 30)
                            .frame(width: 64, height: 52)
                            .background(RoundedRectangle(cornerRadius: 10).fill(Self.tint(r.type).opacity(0.06)))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(r.title).font(.chrome(15, weight: .semibold))
                            Text(verbatim: recentDetail(r)).font(.chrome(12.5)).foregroundStyle(.chromeSecondary)
                        }
                        Spacer(minLength: 0)
                        if model.downloading.contains(r.url) { ProgressView() }
                    }
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color.textBackground))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Recents")
    }

    func recentDetail(_ r: RecentItem) -> String {
        var parts = [r.detail, Self.relative(r.date)]
        if model.downloading.contains(r.url) { parts = [Loc.t("Downloading from iCloud Drive…")] }
        if let s = model.syncCenter?.status(of: r.url) { parts.append("\(s.glyph) \(s.label)") }
        return parts.joined(separator: " · ")
    }

    func recentGrid(_ items: [RecentItem]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 20), count: 4), spacing: 20) {
                ForEach(items) { r in
                    Button {
                        model.onOpen(r.url)
                    } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 14).fill(Self.tint(r.type).opacity(0.06))
                                TypeGlyph(type: r.type, color: Self.tint(r.type)).frame(width: 140, height: 84)
                            }
                            .frame(height: 150)
                            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.secondary.opacity(0.18)))
                            HStack {
                                Text(r.title).font(.chrome(13.5, weight: .semibold)).lineLimit(1)
                                Spacer()
                                Text(Self.relative(r.date)).font(.chrome(12)).foregroundStyle(.chromeSecondary)
                            }
                            HStack(spacing: 6) {
                                if model.downloading.contains(r.url) {
                                    ProgressView().controlSize(.mini)
                                    Text("Downloading from iCloud Drive…").font(.chrome(12.5)).foregroundStyle(
                                        .secondary)
                                } else {
                                    Text(r.detail).font(.chrome(12.5)).foregroundStyle(.chromeSecondary)
                                }
                                if let s = model.syncCenter?.status(of: r.url) {
                                    Text(verbatim: "\(s.glyph) \(s.label)").font(.chrome(12))
                                        .foregroundStyle(Self.problem(s) ? .orange : .secondary).lineLimit(1)
                                }
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Recents")
        }
    }

    static func relative(_ d: Date) -> String {
        let s = Date().timeIntervalSince(d)
        if s < 3600 { return Loc.f("%lld min ago", max(1, Int(s / 60))) }
        if Calendar.current.isDateInToday(d) { return d.formatted(date: .omitted, time: .shortened) }
        if Calendar.current.isDateInYesterday(d) { return Loc.t("Yesterday") }
        if s < 6 * 86_400 { return d.formatted(.dateTime.weekday(.abbreviated)) }
        return d.formatted(.dateTime.month(.abbreviated).day())
    }

    var shelf: some View {
        VStack(alignment: .leading, spacing: 12) {
            #if os(macOS)
            HStack(spacing: 8) {
                Text(model.role.shelfTitle).font(.chrome(16, weight: .semibold)).padding(.trailing, 8)
                shelfChips
            }
            #else
            // The chips scroll sideways when they don't fit beside the title (D404).
            HStack(spacing: 8) {
                Text(model.role.shelfTitle).font(.chrome(16, weight: .semibold)).padding(.trailing, 8)
                    .fixedSize()
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) { shelfChips }
                }
            }
            #endif
            templateRow(StarterLibrary.shelf(model.shelf))
            Button("All templates and blank diagrams…") { model.choosingStarter = true }
                .linkButton().font(.chrome(13))
        }
    }

    @ViewBuilder var shelfChips: some View {
        ForEach(Starter.Shelf.allCases, id: \.self) { cat in
            Button {
                model.shelf = cat
            } label: {
                Text(cat.title)
                    .font(.chrome(13, weight: model.shelf == cat ? .semibold : .regular))
                    .foregroundStyle(model.shelf == cat ? Color.white : .primary)
                    .padding(.horizontal, 12).frame(height: 30)
                    .background(Capsule().fill(model.shelf == cat ? Color.black : Color.secondary.opacity(0.1)))
                    .touchTarget()
            }
            .buttonStyle(.plain)
        }
    }

    func templateRow(_ ts: [Starter]) -> some View {
        #if os(macOS)
        HStack(alignment: .top, spacing: 16) { templateCards(ts) }
            .fixedSize(horizontal: false, vertical: true)
        #else
        // As many as fit across, so each summary has room (D404).
        ColumnsLayout(minimum: 200, spacing: 16) { templateCards(ts) }
        #endif
    }

    func templateCards(_ ts: [Starter]) -> some View {
        ForEach(ts) { t in
            Button {
                model.onTemplate(t)
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    Text(Loc.t(t.kicker)).font(.chrome(10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Self.readable(Self.tint(t.type)))
                    Text(Loc.t(t.name)).font(.chrome(14, weight: .semibold))
                    Text(Loc.t(t.summary)).font(.chrome(12.5)).foregroundStyle(.chromeSecondary)
                        #if os(macOS)
                    .lineLimit(2)
                        #else
                    .fixedSize(horizontal: false, vertical: true)
                        #endif
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color.textBackground))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.secondary.opacity(0.2)))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    var searchResults: some View {
        let hits = model.results
        return VStack(alignment: .leading, spacing: 10) {
            Text(
                hits.isEmpty
                    ? Loc.f("Nothing matches “%@” in recent maps", model.query)
                    : Loc.n("%lld map", "%lld maps", hits.count)
            )
            .font(.chrome(16, weight: .semibold))
            ForEach(hits, id: \.0.url) { r, nodes in
                Button {
                    model.onOpen(r.url)
                } label: {
                    HStack(spacing: 14) {
                        TypeGlyph(type: r.type, color: Self.tint(r.type)).frame(width: 44, height: 30)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(r.title).font(.chrome(15, weight: .semibold))
                            Text(nodes.isEmpty ? r.detail : nodes.joined(separator: " · ")).font(.chrome(13))
                                .foregroundStyle(.chromeSecondary).lineLimit(1)
                        }
                        Spacer()
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.textBackground))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    var emptyState: some View {
        // Artboard 16's card, without its "EMPTY STATE · FIRST LAUNCH AFTER TOUR" header:
        // that labels the artboard's state for the reader, it isn't part of the card.
        VStack(alignment: .leading, spacing: 0) {
            VStack(spacing: 14) {
                Button {
                    if let u = model.tourMap { model.onOpen(u) }
                } label: {
                    Text("My first map").font(.chrome(15, weight: .semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 18).frame(height: 40)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.black))
                        .padding(22)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Color.secondary.opacity(0.07)))
                }
                .buttonStyle(.plain)
                (Text("Your tutorial map is here. Press ") + Text("⌘N").font(.chrome(12, design: .monospaced))
                    + Text(" to start fresh, or drop an .xmind file or a picture anywhere."))
                    .multilineTextAlignment(.center).font(.chrome(13.5)).foregroundStyle(.chromeSecondary)
            }
            .padding(20)
        }
        .sheetWidth(340)
        .background(
            RoundedRectangle(cornerRadius: 16).fill(Color.textBackground).shadow(
                color: .black.opacity(0.12), radius: 18, y: 6))
    }

    func keycap(_ s: String) -> some View {
        // Explicit colours: the audit measured the inherited ones at 2.2:1 in dark mode.
        Text(s).font(.chrome(11, weight: .medium, design: .monospaced)).foregroundStyle(Color.primary)
            .padding(.horizontal, 5).frame(height: 20)
            .background(RoundedRectangle(cornerRadius: 4).fill(Color.controlBackground))
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(.separator))
    }
}

/// Line-art glyphs for each diagram type (Home's New cards and recents), drawn by the
/// type's package: its own `thumbnailLines`, or the drawing its `thumbnail` borrows (OPN-136,
/// D776).
struct TypeGlyph: View {
    let type: DiagramType
    var color: Color

    /// The drawings a package can borrow by name (`DiagramKit.thumbnailIDs`): the lines of each
    /// built-in type that lends its own.
    nonisolated static let lent: [String: [ThumbnailLine]] = Dictionary(
        DiagramKit.builtIns.filter { !$0.thumbnailLines.isEmpty }.compactMap { p in
            p.thumbnail.map { ($0, p.thumbnailLines) }
        }, uniquingKeysWith: { first, _ in first })

    /// Their names, in order.
    static let drawings = lent.keys.sorted()

    /// The name of the drawing a type's cards show, its own or borrowed.
    static func drawing(for type: DiagramType) -> String { DiagramDescriptor[type].thumbnail ?? "mindmap" }

    /// What a type's cards show: its package's own lines, else the drawing it names, else a hub
    /// with spokes.
    static func lines(for type: DiagramType) -> [ThumbnailLine] {
        if let own = DiagramDescriptor[type].kit?.thumbnailLines, !own.isEmpty { return own }
        return lines(drawing(for: type))
    }

    /// The drawing called `drawing`; the mind map's hub for an unknown name.
    nonisolated static func lines(_ drawing: String) -> [ThumbnailLine] {
        lent[drawing] ?? lent["mindmap"] ?? []
    }

    var body: some View {
        let lines = TypeGlyph.lines(for: type)
        Canvas { ctx, s in
            ctx.stroke(TypeGlyph.path(lines, in: s), with: .color(color), lineWidth: max(1.6, s.width / 40))
        }
        .accessibilityHidden(true)
    }

    /// The drawing called `drawing`, in a card of size `s`.
    nonisolated static func path(_ drawing: String, in s: CGSize) -> Path { path(lines(drawing), in: s) }

    /// `lines` in a card of size `s`.
    nonisolated static func path(_ lines: [ThumbnailLine], in s: CGSize) -> Path {
        let w = s.width
        let h = s.height
        var p = Path()
        func at(_ q: ThumbnailLine.Point) -> CGPoint { CGPoint(x: q.x * w, y: q.y * h) }
        func rect(_ b: ThumbnailLine.Box) -> CGRect {
            CGRect(x: b.x * w, y: b.y * h, width: b.width * w, height: b.height * h)
        }
        for line in lines {
            switch line {
            case .line(let points, let closed):
                p.move(to: at(points[0]))
                for q in points.dropFirst() { p.addLine(to: at(q)) }
                if closed { p.closeSubpath() }
            case .box(let b, let corner):
                if corner > 0 {
                    p.addRoundedRect(in: rect(b), cornerSize: CGSize(width: h * corner, height: h * corner))
                } else {
                    p.addRect(rect(b))
                }
            case .ellipse(let b):
                p.addEllipse(in: rect(b))
            case .circle(let x, let top, let diameter, let right):
                let d = h * diameter
                p.addEllipse(in: CGRect(x: w * x + h * right - d / 2, y: h * top, width: d, height: d))
            case .curve(let points):
                p.move(to: at(points[0]))
                for i in stride(from: 2, to: points.count, by: 2) {
                    p.addQuadCurve(to: at(points[i]), control: at(points[i - 1]))
                }
            case .cubic(let points):
                p.move(to: at(points[0]))
                for i in stride(from: 3, to: points.count, by: 3) {
                    p.addCurve(to: at(points[i]), control1: at(points[i - 2]), control2: at(points[i - 1]))
                }
            }
        }
        return p
    }
}
