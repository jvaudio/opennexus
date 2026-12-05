import NexusCore
import NexusKeys
import NexusScene
import NexusTheme
import SwiftUI

extension RGBA {
    var color: Color { Color(.sRGB, red: r, green: g, blue: b, opacity: a) }
}

/// A keycap: monospaced glyphs in a small rounded key.
struct Keycap: View {
    var text: String

    #if os(macOS)
    static let weight = Font.Weight.medium
    #else
    /// Key glyphs are thin strokes (⇥ ↩ ⌦ —), which measure short of 4.5:1 unless bold (D408).
    static let weight = Font.Weight.bold
    #endif

    var body: some View {
        Text(text)
            .font(.chrome(11, weight: Self.weight, design: .monospaced))
            .padding(.horizontal, 6)
            .frame(minWidth: 22, minHeight: 20)
            .background(.background.opacity(0.9), in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.separator))
            .fixedSize()
    }
}

/// Bottom-left: the always-visible state pill and the context hints beside it (P0).
public struct CanvasStatusBar: View {
    var controller: CanvasController
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    public init(controller: CanvasController) { self.controller = controller }

    public var body: some View {
        // Slides right of the navigation panel when it's open; gives way to the threat table,
        // docked along the bottom (artboard 21).
        if !controller.zen && controller.present == nil && !controller.threatTableVisible {
            // Leading in its frame: when hints drop to fit, the rest stay at the left.
            bar.padding(.leading, controller.navTab != nil ? 320 : 0)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// How many hints to try, most first: all, then 6, 4 and 2, each once (a canvas with six
    /// hints would offer 6 twice, which `ViewThatFits` refuses).
    var hintCounts: [Int] {
        Array(Set([hints.count, 6, 4, 2].filter { $0 <= hints.count })).sorted(by: >)
    }

    var bar: some View {
        HStack(spacing: 12) {
            StatePill(mode: controller.mode, theme: controller.theme)
            #if os(macOS)
            // A narrow canvas (Split, a small window) can't fit every hint: drop them from
            // the end rather than run under the zoom control, as on the iPad.
            ViewThatFits(in: .horizontal) {
                ForEach(hintCounts, id: \.self) { n in
                    strip(Array(hints.prefix(n)))
                }
            }
            .padding(.trailing, 230)
            #else
            // The iPhone's bottom toolbar adds topics; only the pill fits beside the zoom
            // control (M47c).
            if sizeClass != .compact {
                // The iPad's canvas can be narrower than every hint: drop them from the end
                // rather than run under the zoom control (M47b).
                ViewThatFits(in: .horizontal) {
                    ForEach(hintCounts, id: \.self) { n in
                        strip(Array(hints.prefix(n)))
                    }
                }
                .padding(.trailing, 230)
            }
            #endif
        }
        .animation(UIMotion.animation(.snappy(duration: 0.18)), value: controller.mode)
    }

    func strip(_ hints: [Hint]) -> some View {
        HStack(spacing: 14) {
            ForEach(hints, id: \.label) { h in
                HStack(spacing: 6) {
                    Keycap(text: h.key)
                    Text(h.label).font(.chrome(13)).foregroundStyle(.chromeSecondary).fixedSize()
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        #if os(macOS)
        .chromeGlass(in: RoundedRectangle(cornerRadius: 12))
        #else
        // Solid on the iPad, as the counts bar is: on glass, the hints' contrast depends on
        // the map behind them (D408).
        .background(Color.textBackground, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(.separator))
        #endif
        .accessibilityElement(children: .combine)
    }

    struct Hint {
        var key: String
        var label: String
    }

    private func key(_ id: CommandID) -> String {
        controller.bindings(for: id).first?.glyphs ?? ""
    }

    var hints: [Hint] {
        switch controller.mode {
        case .edit:
            [
                Hint(key: key(.commitEdit), label: "commit"),
                Hint(key: key(.commitAndAddChild), label: Loc.t("commit + child")),
                Hint(key: key(.lineBreak), label: Loc.t("line break")),
            ]
        case .connect:
            [
                Hint(key: "A S D", label: Loc.t("pick target")), Hint(key: "abc", label: Loc.t("filter by text")),
                Hint(key: "↑↓", label: "move"), Hint(key: "↩", label: "connect"), Hint(key: "esc", label: "cancel"),
            ]
        case .select:
            selectHints + [
                Hint(key: key(.undo), label: "undo"), Hint(key: Loc.t("hold ⌘"), label: Loc.t("all keys")),
            ]
        }
    }

    /// What Tab and Return mean on this kind of canvas, worded as each artboard words it
    /// (19, 20, 22, 23); mind maps and the other structures keep child and sibling.
    private var selectHints: [Hint] {
        // A kit type's package words its keys (OPN-135).
        if let hints = DiagramDescriptor[controller.canvas.type].kit?.hints, !hints.isEmpty {
            return hints.map { Hint(key: key(CommandID(rawValue: $0.command)), label: Loc.t($0.label)) }
        }
        let child = key(.addChild)
        let sibling = key(.addSiblingAfter)
        switch controller.canvas.type {
        // Still here for the flowchart and swimlane, though their packages have moved: their
        // "connect" isn't looked up in the catalog, and a package's labels always are, so the
        // pseudo-localised bar would change (docs/plans/0.6-kit-types-c2.md, Known gaps).
        case .flowchart, .swimlane:
            return [
                Hint(key: child, label: Loc.t("next step")), Hint(key: sibling, label: Loc.t("parallel step")),
                Hint(key: key(.slashMenu), label: Loc.t("shape")), Hint(key: key(.connect), label: "connect"),
            ]
        // Still here for the architecture diagram and the sequence, though their packages have
        // moved: a ticket of its own moves every type's hints, and the sequence's "return
        // message" key (⌥↩) names no command, which a package's hint must
        // (docs/plans/0.6-kit-types-c3.md).
        case .architecture:
            return [
                Hint(key: child, label: Loc.t("dependency")), Hint(key: sibling, label: Loc.t("peer service")),
                Hint(key: key(.boundary), label: Loc.t("wrap in VPC/subnet")),
            ]
        case .sequence:
            return [
                Hint(key: child, label: Loc.t("message to next participant")),
                Hint(key: sibling, label: Loc.t("next message in time")),
                Hint(key: "⌥↩", label: Loc.t("return message")),
            ]
        default:
            return [
                Hint(key: child, label: "child"), Hint(key: sibling, label: "sibling"),
                Hint(key: key(.editKeepText), label: "edit"), Hint(key: key(.connect), label: "connect"),
                Hint(key: key(.convert), label: "convert"), Hint(key: key(.aiGhosts), label: Loc.t("AI ideas")),
            ]
        }
    }
}

/// SELECT / EDIT / CONNECT: shape + colour + word (artboard 02).
public struct StatePill: View {
    var mode: CanvasMode
    var theme: Theme

    public var body: some View {
        let (bg, fg): (Color, Color) =
            switch mode {
            case .select: theme.isDark ? (Color(white: 0.95), Color(white: 0.07)) : (RGBA(hex: "#17171C").color, .white)
            case .edit: (Tokens.Signal.irisLight.color, .white)
            case .connect: (theme.amber.color, RGBA(hex: "#17171C").color)
            }
        HStack(spacing: 8) {
            glyph(fg)
            Text(mode.rawValue.uppercased())
                .font(.chrome(13, weight: .semibold, design: .monospaced))
                .tracking(1.2)
        }
        .foregroundStyle(fg)
        .padding(.horizontal, 12)
        .frame(height: 30)
        .background(bg, in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Loc.f("%@ mode", mode.rawValue.capitalized))
        .accessibilityAddTraits(.isStaticText)
        .accessibilityIdentifier("state-pill")
    }

    @ViewBuilder func glyph(_ c: Color) -> some View {
        switch mode {
        case .select: RoundedRectangle(cornerRadius: 2).fill(c).frame(width: 8, height: 8)
        case .edit: Rectangle().fill(c).frame(width: 2, height: 12)
        case .connect: Rectangle().fill(c).frame(width: 14, height: 2)
        }
    }
}

/// A quiet glass toast, top centre.
public struct ToastView: View {
    var controller: CanvasController

    public init(controller: CanvasController) { self.controller = controller }

    public var body: some View {
        VStack(spacing: 8) {
            ReadOnlyNoticeView(controller: controller)
            if let t = controller.toast {
                Text(t.text)
                    .font(.chrome(13))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .chromeGlass(in: RoundedRectangle(cornerRadius: 10))
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .id(t.serial)
                    .accessibilityIdentifier("toast")
            }
        }
        .animation(UIMotion.animation(.snappy(duration: 0.25)), value: controller.toast)
        .allowsHitTesting(false)
    }
}

/// Hold ⌘ for one second: every key for the current selection, from the registry.
public struct CheatSheetView: View {
    var controller: CanvasController

    public init(controller: CanvasController) { self.controller = controller }

    static let groups: [(String, [CommandID])] = [
        ("CREATE", [.addChild, .addSiblingAfter, .addSiblingBefore, .addParent, .addFloating, .duplicate]),
        (
            Loc.t("MOVE & SELECT"),
            [.selectRight, .extendRight, .selectRoot, .selectSiblings, .moveUp, .promote, .demote]
        ),
        (
            Loc.t("EDIT & STRUCTURE"),
            [
                .editKeepText, .fold, .foldAll, .delete, .deleteKeepChildren, .priority(1), .toggleTodo,
                .structure(2),
            ]
        ),
        (
            Loc.t("CONNECT · CONVERT · AI"),
            [.connect, .convert, .aiGhosts, .aiAccept, .cycleNodeStyle, .smartColor, .undo]
        ),
    ]

    public var body: some View {
        if controller.cheatSheetVisible {
            HStack(alignment: .top, spacing: 28) {
                ForEach(Self.groups, id: \.0) { title, ids in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(Loc.t(title))
                            .font(.chrome(11, weight: .semibold, design: .monospaced))
                            .tracking(1.2)
                            .foregroundStyle(.chromeSecondary)
                        ForEach(ids, id: \.self) { id in
                            if let c = controller.registry[id] {
                                HStack {
                                    Text(Loc.t(c.title)).font(.chrome(13))
                                    Spacer(minLength: 16)
                                    Keycap(text: controller.bindings(for: id).first?.glyphs ?? "—")
                                }
                            }
                        }
                    }
                    .frame(width: 220)
                }
            }
            .padding(24)
            .chromeGlass(in: RoundedRectangle(cornerRadius: 20))
            .transition(.opacity)
            .accessibilityIdentifier("cheat-sheet")
        }
    }
}

/// The Connect mode search field (F2 step 2–3).
struct ConnectFieldView: View {
    let state: ConnectState
    let texts: [RelationshipEnd: String]
    let theme: Theme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text("Connect to").foregroundStyle(.chromeSecondary)
                Text(state.query).fontWeight(.semibold)
                Rectangle().fill(Color.primary).frame(width: 1.5, height: 15)
                Spacer(minLength: 0)
            }
            .font(.chrome(13))
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            if state.offersCreate {
                row(hint: "↩", text: Loc.f("Create new node “%@”", state.query), on: true)
            } else {
                ForEach(Array(state.matches.prefix(5).enumerated()), id: \.offset) { i, m in
                    row(hint: m.hint, text: texts[m.end] ?? "", on: i == state.highlighted)
                }
            }
        }
        .frame(minWidth: 260, alignment: .leading)
        .background(.background, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(theme.amber.color, lineWidth: 1.5))
        .shadow(color: .black.opacity(0.12), radius: 12, y: 6)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibility)
        .accessibilityIdentifier("connect-field")
    }

    var accessibility: String {
        if state.offersCreate { return Loc.f("Connect to new node %@", state.query) }
        let names = state.matches.prefix(5).map { "\($0.hint), \(texts[$0.end] ?? "")" }
        return Loc.f("Connect to. %@", names.joined(separator: "; "))
    }

    func row(hint: String, text: String, on: Bool) -> some View {
        HStack(spacing: 10) {
            Text(hint)
                .font(.chrome(11, weight: .bold, design: .monospaced))
                .foregroundStyle(RGBA(hex: "#17171C").color)
                .frame(minWidth: 20, minHeight: 20)
                .background(theme.amber.color, in: RoundedRectangle(cornerRadius: 5))
            Text(text).font(.chrome(13)).lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(on ? theme.amberSoft.color : .clear)
    }
}
