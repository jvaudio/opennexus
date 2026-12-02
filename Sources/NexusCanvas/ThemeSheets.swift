import NexusCore
import NexusScene
import NexusTheme
import SwiftUI
import UniformTypeIdentifiers

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// The theme builder (artboard 04): start from a theme, change font, palette, canvas,
/// root and branch line, with a live contrast badge; export `.nexustheme` or save. About
/// 380 pt wide, labels stacked above their controls, as the artboard has it.
struct ThemeBuilder: View {
    var controller: CanvasController
    @State var theme: Theme
    var done: () -> Void
    @State private var selectedColor = 0
    @State private var accent = Color(.sRGB, red: 0.88, green: 0.48, blue: 0.37)
    /// The built-in theme "Start from" shows; empty when none is known.
    @State private var base: String

    init(controller: CanvasController, theme: Theme, done: @escaping () -> Void) {
        self.controller = controller
        _theme = State(initialValue: theme)
        _base = State(initialValue: Self.base(of: theme, current: controller.theme))
        self.done = done
    }

    /// The built-in a theme starts from: itself, the canvas's theme for a new one (which
    /// copies it), or the built-in whose canvas and appearance it kept.
    static func base(of theme: Theme, current: Theme) -> String {
        let ids = Set(Theme.builtIn.map(\.id))
        if ids.contains(theme.id) { return theme.id }
        if theme.id.isEmpty, ids.contains(current.id) { return current.id }
        return Theme.builtIn.first { $0.canvas == theme.canvas && $0.isDark == theme.isDark }?.id ?? ""
    }

    var report: ContrastChecker.Report { ContrastChecker.check(theme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(theme.id.isEmpty ? Loc.t("New Theme") : Loc.t("Edit Theme")).font(.title3.bold())
                Spacer()
                Text(report.badge)
                    .font(.chrome(11, weight: .semibold, design: .monospaced))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .foregroundStyle(report.passes ? Color.green : Color.red)
                    .background(
                        (report.passes ? Color.green : Color.red).opacity(0.12), in: RoundedRectangle(cornerRadius: 5)
                    )
                    .help(
                        report.passes
                            ? Loc.t("Every node style meets the target") : Loc.f("Lowest: %@", report.worst)
                    )
                    .accessibilityLabel(Loc.f("Contrast %@", report.badge))
            }
            Divider()
            field(Loc.t("Name")) { TextField("Name", text: $theme.name).textFieldStyle(.roundedBorder).labelsHidden() }
            HStack(alignment: .top, spacing: 12) {
                field(Loc.t("Start from")) {
                    Picker(Loc.t("Start from"), selection: Binding(get: { base }, set: { id in start(from: id) })) {
                        if base.isEmpty { Text("Choose…").tag("") }
                        ForEach(Theme.builtIn) { Text($0.name).tag($0.id) }
                    }
                    .labelsHidden()
                }
                field(Loc.t("Diagram font")) {
                    Picker(Loc.t("Diagram font"), selection: $theme.font) {
                        Text("New York").tag("serif")
                        Text("SF Pro").tag("system")
                        Text("SF Mono").tag("mono")
                        Text("Handwriting").tag("hand")
                    }
                    .labelsHidden()
                }
            }
            field(Loc.t("Branch palette")) {
                HStack(spacing: 8) {
                    ForEach(Array(theme.palette.enumerated()), id: \.offset) { i, c in
                        Swatch(color: c, selected: i == selectedColor, size: 36) { selectedColor = i }
                    }
                }
                HStack(spacing: 8) {
                    ColorPicker(
                        Loc.t("Selected colour"),
                        selection: Binding(
                            get: { theme.palette[min(selectedColor, theme.palette.count - 1)].color },
                            set: { theme.palette[min(selectedColor, theme.palette.count - 1)] = RGBA(color: $0) })
                    )
                    .labelsHidden()
                    .accessibilityLabel(Loc.t("Selected colour"))
                    Spacer()
                    ColorPicker("", selection: $accent).labelsHidden()
                        .accessibilityLabel("Custom colour")
                    Button("Generate from one accent…") {
                        let g = ColorPalette.generated(from: RGBA(color: accent))
                        theme.palette = g.colors + Array(g.colors.prefix(2))
                    }
                }
                .font(.chrome(12))
            }
            HStack(alignment: .top, spacing: 12) {
                field(Loc.t("Canvas")) {
                    HStack(spacing: 6) {
                        ColorPicker(
                            "", selection: Binding(get: { theme.canvas.color }, set: { theme.canvas = RGBA(color: $0) })
                        )
                        .labelsHidden()
                        .accessibilityLabel("Custom colour")
                        Picker("", selection: Binding(get: { gridName }, set: { setGrid($0) })) {
                            Text("Plain").tag("plain")
                            Text("Dots").tag("dots")
                            Text("Lines").tag("lines")
                        }
                        .labelsHidden()
                    }
                }
                // Only as wide as it needs, so Root's longer choice isn't cut short.
                .fixedSize()
                field(Loc.t("Root")) {
                    HStack(spacing: 6) {
                        ColorPicker(
                            "",
                            selection: Binding(
                                get: { theme.root.background.color }, set: { theme.root.background = RGBA(color: $0) })
                        )
                        .labelsHidden()
                        .accessibilityLabel("Custom colour")
                        Picker(
                            "",
                            selection: Binding(
                                get: { theme.rootRadius >= 99 ? "pill" : "rounded" },
                                set: { theme.rootRadius = $0 == "pill" ? 999 : Tokens.Radius.root })
                        ) {
                            Text("Filled · Rounded").tag("rounded")
                            Text("Filled · Pill").tag("pill")
                        }
                        .labelsHidden()
                    }
                }
            }
            field(Loc.t("Branch line")) {
                Segments(
                    options: [
                        ("curved", Loc.t("Curved")), ("straight", Loc.t("Straight")), ("elbow", Loc.t("Elbow")),
                        ("rounded", Loc.t("Rounded")), ("tapered", Loc.t("Tapered")),
                    ],
                    selection: theme.lineTaper == true ? "tapered" : theme.lineShape
                ) { id in
                    // Tapered is a curved line drawn thick → thin, as Format › Branch line has it.
                    theme.lineTaper = id == "tapered" ? true : nil
                    theme.lineShape = id == "tapered" ? "curved" : id
                }
            }
            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Per diagram type").font(.chrome(13, weight: .semibold))
                    ForEach(Self.colorModeRows(), id: \.key) { row in modeRow(row) }
                }
                .font(.chrome(12))
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Spacer()
            HStack {
                Button("Cancel", role: .cancel) { done() }
                Spacer()
                Button("Export .nexustheme") { export() }
                Button("Save Theme") {
                    if theme.id.isEmpty {
                        controller.saveCurrentAsTheme(named: theme.name.isEmpty ? "My Theme" : theme.name, base: theme)
                    } else {
                        controller.saveTheme(theme)
                    }
                    done()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .fixedWidth(380)
    }

    /// A label stacked above its control, as the artboard lays the form out.
    func field(_ label: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.chrome(12, weight: .medium)).foregroundStyle(.chromeSecondary)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// A row of the theme's colour modes per diagram type (OPN-136): each type's
    /// `colorModeRow`. Types whose rows have one label share it: it reads the first type's
    /// mode and sets every one of theirs, and offers the first type's modes.
    struct ColorModeRow: Equatable {
        var label: String
        /// The first type's id: the mode the row shows.
        var key: String
        /// Every type the row sets, by id.
        var types: [String]
        var modes: [String]
        /// What the row shows when the theme has no mode for `key` (a type the theme's
        /// defaults don't know): the first type's own colour mode when the row offers it,
        /// else the first mode the row lists.
        var fallback: String
    }

    /// The mode a row shows for a theme's `colorModes`.
    static func shownMode(_ row: ColorModeRow, in colorModes: [String: String]) -> String {
        colorModes[row.key] ?? row.fallback
    }

    /// The rows, in the order of each row's first type.
    static func colorModeRows(_ descriptors: [DiagramDescriptor] = DiagramDescriptor.all) -> [ColorModeRow] {
        var rows: [ColorModeRow] = []
        for d in descriptors {
            guard let r = d.colorModeRow else { continue }
            if let i = rows.firstIndex(where: { $0.label == r.label }) {
                rows[i].types.append(d.type.rawValue)
            } else {
                let id = d.type.rawValue
                let own = d.colorMode.flatMap { r.modes.contains($0) ? $0 : nil }
                let fallback = own ?? r.modes.first ?? DiagramKit.colorModes[0]
                rows.append(ColorModeRow(label: r.label, key: id, types: [id], modes: r.modes, fallback: fallback))
            }
        }
        return rows
    }

    /// What each colour mode is called in a row.
    static var modeTitles: [String: String] {
        ["branch": Loc.t("Colour by branch"), "type": Loc.t("Colour by node type"), "risk": Loc.t("Colour by risk")]
    }

    func modeRow(_ row: ColorModeRow) -> some View {
        let options = Dictionary(row.modes.map { ($0, Self.modeTitles[$0] ?? $0) }, uniquingKeysWith: { a, _ in a })
        return HStack {
            Text(Loc.t(row.label)).foregroundStyle(.chromeSecondary)
            Spacer()
            Picker(
                "",
                selection: Binding(
                    get: { Self.shownMode(row, in: theme.colorModes) },
                    set: { v in
                        for t in row.types { theme.colorModes[t] = v }
                    })
            ) {
                ForEach(options.sorted(by: { $0.key < $1.key }), id: \.key) { Text($0.value).tag($0.key) }
            }
            .labelsHidden()
            .fixedSize()
        }
    }

    var gridName: String {
        switch theme.grid {
        case .none: "plain"
        case .dots: "dots"
        case .lines: "lines"
        }
    }

    func setGrid(_ name: String) {
        let c = theme.grid.color ?? theme.ink.alpha(0.12)
        theme.grid =
            name == "plain" ? .none : name == "dots" ? .dots(color: c, spacing: 22) : .lines(color: c, spacing: 24)
    }

    func start(from id: String) {
        guard !id.isEmpty else { return }
        base = id
        let keepID = theme.id
        let keepName = theme.name
        theme = Theme.named(id)
        theme.id = keepID
        theme.name = keepName
    }

    func export() {
        let name = (theme.name.isEmpty ? "Theme" : theme.name) + "." + ThemeCodec.fileExtension
        var t = theme
        if t.id.isEmpty { t.id = "custom-" + t.name.lowercased().replacingOccurrences(of: " ", with: "-") }
        #if os(macOS)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: ThemeCodec.fileExtension) ?? .json]
        panel.nameFieldStringValue = name
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? ThemeCodec.encode(t).write(to: url)
        #else
        let url = FileManager.default.temporaryDirectory.appending(path: name)
        guard (try? ThemeCodec.encode(t).write(to: url)) != nil else { return }
        PlatformOpen.export(url)
        #endif
    }
}

/// The custom colour theme editor (FMT-3 › New colour theme): six branch colours, a
/// root colour and a live contrast check.
struct ColourThemeEditor: View {
    var controller: CanvasController
    @State var palette: ColorPalette
    var done: () -> Void
    @State private var selected = 0
    @State private var hex = ""

    init(controller: CanvasController, palette: ColorPalette, done: @escaping () -> Void) {
        self.controller = controller
        var p = palette
        while p.colors.count < 6 { p.colors.append(p.colors.last ?? .white) }
        _palette = State(initialValue: p)
        self.done = done
    }

    var check: (passing: Int, total: Int) { ContrastChecker.paletteCount(palette.colors, on: controller.theme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(palette.id.isEmpty ? Loc.t("New colour theme") : Loc.t("Edit colour theme")).font(.title3.bold())
            Divider()
            LabeledContent("Name") { TextField("Name", text: $palette.name).textFieldStyle(.roundedBorder) }
            Text("6 BRANCH COLOURS · REORDER WITH THE ARROWS").font(.chrome(11, weight: .semibold))
                .foregroundStyle(.chromeSecondary)
            HStack(spacing: 8) {
                ForEach(Array(palette.colors.enumerated()), id: \.offset) { i, c in
                    Swatch(color: c, selected: i == selected, size: 44) {
                        selected = i
                        hex = c.hex
                    }
                }
            }
            HStack {
                Button {
                    move(-1)
                } label: {
                    Image(systemName: "arrow.left")
                }.disabled(selected == 0)
                Button {
                    move(1)
                } label: {
                    Image(systemName: "arrow.right")
                }.disabled(selected == palette.colors.count - 1)
                ColorPicker(
                    "",
                    selection: Binding(
                        get: { palette.colors[selected].color },
                        set: {
                            palette.colors[selected] = RGBA(color: $0)
                            hex = palette.colors[selected].hex
                        })
                )
                .labelsHidden()
                .accessibilityLabel("Custom colour")
                TextField("#RRGGBB", text: $hex)
                    .textFieldStyle(.roundedBorder)
                    .font(.chrome(12, design: .monospaced))
                    .onSubmit { if let c = RGBA(hexString: hex) { palette.colors[selected] = c } }
            }
            PanelRow(label: Loc.t("Root colour")) {
                ColorPicker(
                    "",
                    selection: Binding(
                        get: { (palette.root ?? controller.theme.root.background).color },
                        set: { palette.root = RGBA(color: $0) })
                )
                .labelsHidden()
                .accessibilityLabel("Custom colour")
            }
            PanelRow(label: Loc.t("Contrast check")) {
                let ok = check.passing == check.total
                Text(
                    ok ? Loc.f("AA on all %lld", check.total) : Loc.f("AA on %lld of %lld", check.passing, check.total)
                )
                .font(.chrome(11, weight: .semibold, design: .monospaced))
                .padding(.horizontal, 8).padding(.vertical, 3)
                .foregroundStyle(ok ? Color.green : Color.orange)
                .background((ok ? Color.green : Color.orange).opacity(0.12), in: RoundedRectangle(cornerRadius: 5))
            }
            Spacer()
            HStack {
                Button("Cancel", role: .cancel) { done() }
                Spacer()
                Button("Preview") { controller.previewPalette(palette) }
                Button("Save") {
                    var p = palette
                    if p.id.isEmpty { p.id = "custom-" + p.name.lowercased().replacingOccurrences(of: " ", with: "-") }
                    controller.savePalette(p)
                    done()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .fixedWidth(440, height: 470)
        .onAppear { hex = palette.colors.first?.hex ?? "" }
    }

    func move(_ d: Int) {
        let j = selected + d
        guard palette.colors.indices.contains(j) else { return }
        palette.colors.swapAt(selected, j)
        selected = j
    }
}
