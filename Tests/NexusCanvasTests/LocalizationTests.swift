import AppKit
import Foundation
import NexusCore
import SwiftUI
import Testing

@testable import NexusCanvas
@testable import NexusKeys
@testable import NexusScene

/// M10: localisation scaffolding. The String Catalog holds every data-driven string
/// (commands, Settings), and pseudo-localisation shows where text would truncate.
@MainActor
@Suite(.serialized) struct LocalizationTests {
    static let catalogURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "Sources/NexusScene/Resources/Localizable.xcstrings")

    /// Every string the app shows from the registry and the Settings schema, with a
    /// comment saying where it appears.
    static func sourceStrings() -> [String: String] {
        var out: [String: String] = [:]
        for d in CommandRegistry.standard.commands {
            out[d.title] = "Command title (menus, palette, cheat sheet, Settings › Shortcuts)"
            if !d.note.isEmpty { out[d.note] = out[d.note] ?? "Command note (palette subtitle)" }
            out[d.category.rawValue] = out[d.category.rawValue] ?? "Command category"
        }
        for (title, _) in CheatSheetView.groups { out[title] = out[title] ?? "Cheat sheet column" }
        for p in SettingsSchema.panes {
            out[p.title] = out[p.title] ?? "Settings pane"
            out[p.subtitle] = out[p.subtitle] ?? "Settings pane subtitle"
            for s in p.sections {
                if !s.title.isEmpty { out[s.title] = out[s.title] ?? "Settings section" }
                if let f = s.footnote { out[f] = out[f] ?? "Settings footnote" }
                for r in s.rows {
                    if !r.title.isEmpty { out[r.title] = out[r.title] ?? "Settings row" }
                    if let d = r.detail { out[d] = out[d] ?? "Settings row detail" }
                    if let l = r.locked { out[l] = out[l] ?? "Why a Settings row is locked" }
                    switch r.kind {
                    case .segmented(let o), .menu(let o):
                        for x in o { out[x.label] = out[x.label] ?? "Settings option" }
                    case .info(let v): out[v] = out[v] ?? "Settings value"
                    default: break
                    }
                }
            }
        }
        // Names that live in NexusCore's data and are looked up where they're shown.
        for d in DiagramDescriptor.all {
            out[d.name] = out[d.name] ?? "Diagram type"
            out[d.summary] = out[d.summary] ?? "Diagram type summary (starter picker)"
            for i in DiagramCatalog.nodeTypes(for: d.type) { out[i.name] = out[i.name] ?? "Node type (\(d.name))" }
        }
        for (s, comment) in dataStrings() { out[s] = out[s] ?? comment }
        for c in StarterCategory.allCases { out[c.title] = out[c.title] ?? "Starter category (starter picker)" }
        for c in StarterCollection.allCases {
            out[c.title] = out[c.title] ?? "Starter collection (the starter picker's sidebar)"
        }
        for s in StarterLibrary.all {
            out[s.name] = out[s.name] ?? "Starter name (Home's template shelf, starter picker)"
            out[s.summary] = out[s.summary] ?? "Starter summary (Home's template shelf, starter picker)"
            out[s.kicker] = out[s.kicker] ?? "Starter kicker, small capitals over its name"
        }
        for g in GuideLibrary.all {
            for st in g.steps {
                out[st.title] = out[st.title] ?? "Guide step (Guide mode, \(g.id))"
                if !st.tip.isEmpty {
                    out[st.tip] =
                        out[st.tip]
                        ?? "Guide tip (\(g.id)). Keep each {command.id} as it is: it shows the command's keys."
                }
            }
        }
        for i in DiagramCatalog.icons { out[i.name] = out[i.name] ?? "Icon name" }
        for c in Stride.allCases { out[c.name] = out[c.name] ?? "STRIDE category" }
        for r in Stride.risks + Stride.statuses { out[r] = out[r] ?? "Threat risk or status" }
        for (literal, file) in literals() { out[literal] = out[literal] ?? "UI text (\(file))" }
        for k in formatKeys() { out[k.key] = out[k.key] ?? k.comment }
        for (key, comment) in messageKeys() { out[key] = out[key] ?? comment }
        out[""] = nil
        return out
    }

    /// The other strings in a type's data that the interface passes through `Loc.t` (OPN-136):
    /// its theme row's label, its kinds' captions, its package's key hint labels and the reasons it refuses a
    /// connection (the threat model's, borrowed from the data flow package, are the same).
    static func dataStrings() -> [(String, String)] {
        var out: [(String, String)] = []
        for d in DiagramDescriptor.all {
            if let row = d.colorModeRow { out.append((row.label, "Theme editor: a row of colour modes by type")) }
            for k in d.kit?.nodeKinds ?? [] {
                out.append((k.caption, "Caption over a node of this type (\(d.name)), in capitals"))
            }
            for h in d.kit?.hints ?? [] { out.append((h.label, "Key hint (\(d.name)), after the key it explains")) }
            for c in (d.ruleSource ?? d.kit)?.connections ?? [] {
                if let why = c.why { out.append((why, "Why a flow isn’t allowed (\(d.name))")) }
            }
            for k in d.kit?.edgeKinds ?? [] {
                if let name = k.name { out.append((name, "A kind of relationship (\(d.name)), picked after Connect")) }
            }
        }
        return out
    }

    /// Literal SwiftUI strings in the chrome (`Text("…")`, `Button("…")`, `.help("…")`…).
    /// They resolve against the app's main bundle, which gets this catalog's compiled
    /// strings at build time (the app target's "Localized strings" phase). Text with
    /// values in it goes through `Loc.f` and `Loc.n` instead (`formatKeys`).
    static func literals() -> [(String, String)] {
        var out: [(String, String)] = []
        for (name, text) in sources() {
            for m in text.matches(of: uiLiteral) {
                let s = String(m.output.1)
                guard s.contains(where: \.isLetter), !s.contains("\\(") else { continue }
                out.append((unescape(m.output.1), name))
            }
        }
        return out
    }

    /// A `Section` is SwiftUI's or a view type named like one (`PanelSection`), not any
    /// call whose name ends in it, such as a reader's `readSection("x")` (OPN-298).
    nonisolated(unsafe) static let uiLiteral =
        /(?:Text|Button|Label|Toggle|TextField|Picker|Menu|\b(?:[A-Z]\w*)?Section|\.help|\.accessibilityLabel|\.accessibilityHint|\.accessibilityValue|\.navigationTitle|LabeledContent|TableColumn|\.alert|\.confirmationDialog)\(\s*"((?:[^"\\]|\\.)*)"/
        .wordBoundaryKind(.simple)

    /// Text handed to a toast, an alert, a panel, the tour coach or AppKit chrome (menus,
    /// accessibility labels, tooltips) must already be localised.
    nonisolated(unsafe) static let messageLiteral =
        /(?:(?:showToast|showInfo|showDropHint|\.wrong|setAccessibilityLabel)\(|(?:addButton|addItem)\(withTitle:|NSMenu(?:Item)?\(title:|\.toolTip =|(?:messageText|informativeText|\.prompt|\.message|self\.error) =)\s*"((?:[^"\\]|\\.)*)"/

    /// Undo action names: `perform("Add Child Topic")`, looked up when the undo menu shows them.
    nonisolated(unsafe) static let undoName =
        /(?:perform|commitDocument|patch)\(\s*(?:actionName:\s*)?"((?:[^"\\]|\\.)*)"/

    /// A `Loc.f` or `Loc.n` key; `one` is the English singular of a count phrase.
    struct FormatKey: Hashable {
        var key: String
        var one: String?
        var file: String
        var comment: String {
            one == nil ? "Text with values filled in (\(file))" : "Count phrase with plural variants (\(file))"
        }
    }

    static func sources() -> [(name: String, text: String)] {
        let repo = catalogURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        var out: [(String, String)] = []
        for dir in [
            "Sources/NexusCanvas", "Sources/NexusScene", "Sources/NexusCore", "Sources/NexusAI",
            "Sources/NexusInterchange", "Sources/NexusTouch", "App/OpenNexus", "App/iOS/OpenNexus",
            "App/iOS/Extensions",
        ] {
            let urls =
                FileManager.default.enumerator(at: repo.appending(path: dir), includingPropertiesForKeys: nil)?
                .compactMap { $0 as? URL } ?? []
            for f in urls where f.pathExtension == "swift" {
                guard let text = try? String(contentsOf: f, encoding: .utf8) else { continue }
                let code = text.split(separator: "\n", omittingEmptySubsequences: false)
                    .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
                out.append((f.lastPathComponent, code.joined(separator: "\n")))
            }
        }
        return out
    }

    static func unescape(_ s: Substring) -> String {
        String(s).replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\n", with: "\n")
    }

    /// Every `Loc.f("…"` and `Loc.n("…", "…"` in the chrome.
    static func formatKeys() -> [FormatKey] {
        var out: [FormatKey] = []
        for (name, text) in sources() {
            for m in text.matches(of: /(?:Loc|CoreText)\.f\(\s*"((?:[^"\\]|\\.)*)"/) {
                out.append(FormatKey(key: unescape(m.output.1), file: name))
            }
            for m in text.matches(of: /(?:Loc|CoreText)\.n\(\s*"((?:[^"\\]|\\.)*)",\s*"((?:[^"\\]|\\.)*)"/) {
                out.append(FormatKey(key: unescape(m.output.2), one: unescape(m.output.1), file: name))
            }
        }
        return out
    }

    /// `Loc.t("…")` keys and undo action names.
    static func messageKeys() -> [(String, String)] {
        var out: [(String, String)] = []
        for (name, text) in sources() {
            for m in text.matches(of: /(?:Loc|CoreText)\.t\(\s*"((?:[^"\\]|\\.)*)"/) {
                out.append((unescape(m.output.1), "UI text (\(name))"))
            }
            for m in text.matches(of: undoName) where !m.output.1.contains("\\(") {
                out.append((unescape(m.output.1), "Undo action name (\(name))"))
            }
        }
        return out
    }

    static func catalogKeys() throws -> Set<String> {
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: catalogURL)) as? [String: Any]
        return Set((json?["strings"] as? [String: Any])?.keys.map { $0 } ?? [])
    }

    @Test func catalogCoversEveryDataDrivenString() throws {
        let missing = Set(Self.sourceStrings().keys).subtracting(try Self.catalogKeys())
        #expect(
            missing.isEmpty,
            "\(missing.count) strings missing from Localizable.xcstrings (NEXUS_WRITE_CATALOG=1 swift test --filter writeStringCatalog): \(missing.sorted().prefix(5))"
        )
    }

    @Test func lookupsFallBackToEnglishAndPseudoLanguageLengthens() {
        #expect(Loc.t("Add Child Topic") == "Add Child Topic")
        Loc.pseudo = true
        defer { Loc.pseudo = false }
        let p = Loc.t("Add Child Topic")
        #expect(p.hasPrefix("⟦Ådd Çhíld Töpíç") && p.count >= Int(Double("Add Child Topic".count) * 1.4))
        #expect(Loc.pseudolocalize("%d topics").contains("%d"), "placeholders survive")
        #expect(Loc.pseudolocalize("Press {topic.addChild} now").contains("{topic.addChild}"), "guide tokens survive")
    }

    @Test func countPhrasesUseTheCatalogsPluralVariants() {
        #expect(Loc.n("%lld topic", "%lld topics", 1) == "1 topic")
        #expect(Loc.n("%lld topic", "%lld topics", 2) == "2 topics")
        #expect(Loc.n("%lld topic", "%lld topics", 0) == "0 topics")
        #expect(Loc.n("%lld unknown thing", "%lld unknown things", 1) == "1 unknown thing", "falls back to English")
        let dict = Loc.bundle.url(forResource: "Localizable", withExtension: "stringsdict")
            .flatMap { NSDictionary(contentsOf: $0) }
        #expect(dict?["%lld topics"] != nil, "the plural variants compile into the bundle's stringsdict")
    }

    /// SwiftUI would look an interpolated literal up by a format key that no catalog
    /// holds, a hand-written `n == 1 ? "topic" : "topics"` only knows English, and a
    /// toast or alert shows its `String` as given.
    @Test func chromeTextWithValuesGoesThroughLoc() {
        var found: [String] = []
        for (name, text) in Self.sources() {
            for m in text.matches(of: Self.uiLiteral) where m.output.1.contains("\\(") {
                if Self.outsideInterpolations(m.output.1).contains(where: \.isLetter) {
                    found.append("\(name): \(m.output.0)")
                }
            }
            for m in text.matches(of: /\\\([^"\n]*== 1 \? "/) { found.append("\(name): \(m.output)") }
            for m in text.matches(of: Self.messageLiteral) { found.append("\(name): \(m.output.0)") }
            for m in text.matches(of: Self.undoName) where m.output.1.contains("\\(") {
                found.append("\(name): \(m.output.0)")
            }
        }
        #expect(found.isEmpty, "use Loc.f / Loc.n: \(found.prefix(5))")
    }

    /// OPN-298: a helper whose name only ends in `Section` isn't interface text, and every
    /// kind of call the check caught before still is: each name, each modifier, and the
    /// calls whose names end in one (`PanelSection`, `LabeledMenu`, `ColorPicker`…).
    @Test func theLiteralCheckMatchesInterfaceCallsOnly() {
        func caught(_ code: String) -> [String] { code.matches(of: Self.uiLiteral).map { String($0.output.1) } }
        for helper in [#"readSection("x")"#, #"try manifest.readSection("x")"#, #"let s = nextSection("x")"#] {
            #expect(caught(helper).isEmpty, "\(helper)")
        }
        let calls = [
            #"Text("x")"#, #"Button("x")"#, #"Label("x", systemImage: "gear")"#, #"Toggle("x", isOn: $on)"#,
            #"TextField("x", text: $name)"#, #"Picker("x", selection: $pick)"#, #"Menu("x")"#, #"Section("x")"#,
            "Section(\n    \"x\")", #"SwiftUI.Section("x")"#, #"LabeledContent("x")"#, #"TableColumn("x")"#,
            #".help("x")"#, #"view.help("x")"#, #".accessibilityLabel("x")"#, #".accessibilityHint("x")"#,
            #".accessibilityValue("x")"#, #".navigationTitle("x")"#, #".alert("x", isPresented: $shown)"#,
            #".confirmationDialog("x", isPresented: $shown)"#, #"PanelSection("x")"#, #"LabeledMenu("x")"#,
            #"ColorPicker("x", selection: $color)"#, #"DatePicker("x", selection: $date)"#, #"textToggle("x")"#,
            #"StyledText("x")"#,
        ]
        for call in calls { #expect(caught(call) == ["x"], "\(call)") }
        // And in the sources: the format panel's canvas section.
        #expect(Self.literals().contains { $0.0 == "Canvas" && $0.1 == "FormatPanelMap.swift" })
    }

    /// Settings › AI's own views (its model rows and the Providers card) and the messages the
    /// Providers rows show (OPN-329). The catalog check above sees only literals in calls that
    /// look themselves up; these files also hand plain `String`s to `Text`, which shows them as
    /// given, so here every literal must be a catalog key or one of `aiPaneNonText`.
    static let aiPaneFiles = ["AISettingsView.swift", "ProvidersCard.swift", "ProviderSettings.swift"]

    /// The literals in those files that are never shown as interface text, with what they are.
    static let aiPaneNonText: [String: String] = [
        "org.opennexus.ai": "the Keychain service the keys are saved under",
        "OpenNexus AI provider key": "the Keychain item's label, shown in Keychain Access, not in the app",
        "ai.providerConfigs": "a Preferences key",
        "network.enabled": "a Preferences key",
        "network.ai": "a Preferences key",
        "largecircle.fill.circle": "an SF Symbol",
        "circle": "an SF Symbol",
    ]

    /// The literals in `code` with letters outside their interpolations that aren't catalog
    /// keys: not the text of a `Loc.t`, `Loc.f` or `Loc.n` call or of a SwiftUI call that looks
    /// itself up (`uiLiteral`), not an accessibility identifier and not in `nonText`.
    static func textLiterals(in code: String, nonText: [String: String] = [:]) -> [String] {
        var keys = Set<String.Index>()
        for m in code.matches(of: uiLiteral) { keys.insert(m.output.1.startIndex) }
        for m in code.matches(of: /(?:Loc|CoreText)\.[tf]\(\s*"((?:[^"\\]|\\.)*)"/) {
            keys.insert(m.output.1.startIndex)
        }
        for m in code.matches(of: /(?:Loc|CoreText)\.n\(\s*"((?:[^"\\]|\\.)*)",\s*"((?:[^"\\]|\\.)*)"/) {
            keys.insert(m.output.1.startIndex)
            keys.insert(m.output.2.startIndex)
        }
        for m in code.matches(of: /\.accessibilityIdentifier\(\s*"((?:[^"\\]|\\.)*)"/) {
            keys.insert(m.output.1.startIndex)
        }
        return stringLiterals(in: code).filter { s in
            !keys.contains(s.startIndex) && outsideInterpolations(s).contains(where: \.isLetter)
                && nonText[unescape(s)] == nil
        }
        .map { "\"\($0)\"" }
    }

    /// Every string literal in `code` (its text between the quotes), those inside another's
    /// interpolation too, skipping comments. Enough of Swift's syntax for the chrome: plain,
    /// multi-line and `#"…"#` literals.
    static func stringLiterals(in code: String) -> [Substring] {
        var out: [Substring] = []
        var i = code.startIndex
        func at(_ s: String) -> Bool { code[i...].hasPrefix(s) }
        func skip(_ n: Int = 1) { i = code.index(i, offsetBy: n, limitedBy: code.endIndex) ?? code.endIndex }
        /// Code up to the `)` that closes an interpolation (`inner`), or to the end.
        func scanCode(inner: Bool) {
            var depth = 0
            while i < code.endIndex {
                if at("//") {
                    while i < code.endIndex, code[i] != "\n" { skip() }
                } else if at("/*") {
                    skip(2)
                    while i < code.endIndex, !at("*/") { skip() }
                    skip(2)
                } else if at("\"") || at("#\"") {
                    scanLiteral()
                } else if code[i] == "(" {
                    depth += 1
                    skip()
                } else if code[i] == ")" {
                    skip()
                    if inner, depth == 0 { return }
                    depth -= 1
                } else {
                    skip()
                }
            }
        }
        func scanLiteral() {
            let raw = at("#")
            if raw { skip() }
            let quote = at("\"\"\"") ? "\"\"\"" : "\""
            skip(quote.count)
            let close = raw ? quote + "#" : quote
            let start = i
            while i < code.endIndex, !at(close) {
                if raw ? at("\\#(") : at("\\(") {
                    skip(raw ? 3 : 2)
                    scanCode(inner: true)
                } else if !raw, code[i] == "\\" {
                    skip(2)
                } else {
                    skip()
                }
            }
            out.append(code[start..<i])
            skip(close.count)
        }
        scanCode(inner: false)
        return out
    }

    /// OPN-329: a literal the AI pane would show as given fails here.
    @Test func theAIPaneShowsOnlyCatalogText() {
        let files = Self.sources().filter { Self.aiPaneFiles.contains($0.name) }
        #expect(Set(files.map(\.name)) == Set(Self.aiPaneFiles), "a file was renamed or moved: update aiPaneFiles")
        var found: [String] = []
        for (name, text) in files {
            for s in Self.textLiterals(in: text, nonText: Self.aiPaneNonText) { found.append("\(name): \(s)") }
        }
        #expect(
            found.isEmpty,
            "pass interface text through Loc.t / Loc.f / Loc.n, or add a literal that isn't text to aiPaneNonText: \(found.prefix(5))"
        )
    }

    @Test func theAIPaneCheckFindsTextShownAsGiven() {
        let shownAsGiven = """
            modelRow(title: "Local model", detail: "Bring a model.")
            Text(ok ? "ready" : Loc.t("unavailable"))
            Text("\\(n) \\(n == 1 ? "model" : "models")")
            let tip = #"Paste a "key""#
            let long = \"""
                Several lines
                \"""
            """
        #expect(
            Self.textLiterals(in: shownAsGiven) == [
                #""Local model""#, #""Bring a model.""#, #""ready""#, #""model""#, #""models""#,
                #""Paste a "key"""#, "\"\n    Several lines\n    \"",
            ])
        let keys = """
            Text(Loc.t("Saved in the Keychain"))  // "a comment"
            /* "a block comment" */
            Loc.f("Use %@", name)
            Loc.n("%lld model", "%lld models", n)
            Button("Save Key") {}
            Toggle("", isOn: $on)
            Text("\\(count)")
            Loc.f("%@ lists %@ models.", name, "\\(count)")
            .accessibilityIdentifier("settings.provider.\\(id.rawValue).model")
            Image(systemName: "circle")
            """
        #expect(Self.textLiterals(in: keys, nonText: ["circle": "an SF Symbol"]).isEmpty)
    }

    /// "Slide \(i) of \(n)" → "Slide  of ". An interpolation cut short by a nested
    /// literal drops the rest.
    static func outsideInterpolations(_ s: Substring) -> String {
        var out = ""
        var depth = 0
        var i = s.startIndex
        while i < s.endIndex {
            if s[i...].hasPrefix("\\(") {
                depth += 1
                i = s.index(i, offsetBy: 2)
                continue
            }
            if depth > 0 {
                if s[i] == "(" { depth += 1 } else if s[i] == ")" { depth -= 1 }
            } else {
                out.append(s[i])
            }
            i = s.index(after: i)
        }
        return out
    }

    @Test func pluralKeysHaveOneCountAndBothEnglishForms() throws {
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: Self.catalogURL)) as? [String: Any]
        let strings = json?["strings"] as? [String: [String: Any]] ?? [:]
        for k in Self.formatKeys() {
            guard let one = k.one else { continue }
            #expect(k.key.ranges(of: "%").count == 1 && k.key.contains("%lld"), "\(k.key): exactly one %lld")
            #expect(one.ranges(of: "%").count == 1 && one.contains("%lld"), "\(one): exactly one %lld")
            let plural =
                ((strings[k.key]?["localizations"] as? [String: Any])?["en"] as? [String: Any]).flatMap {
                    ($0["variations"] as? [String: Any])?["plural"] as? [String: [String: [String: String]]]
                }
            #expect(plural?["one"]?["stringUnit"]?["value"] == one, "\(k.key) (\(k.file))")
            #expect(plural?["other"]?["stringUnit"]?["value"] == k.key, "\(k.key) (\(k.file))")
        }
    }

    /// Adds the strings the catalog lacks, with their comments (and English plural forms),
    /// at the top of its `strings`, and leaves every other byte as it is: existing entries,
    /// their translations and order, and the entries it doesn't scan (OPN-330: a new diagram
    /// type's strings go in without rewriting the file). A string no longer used is removed
    /// by hand.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["NEXUS_WRITE_CATALOG"] != nil))
    func writeStringCatalog() throws {
        let text = try String(contentsOf: Self.catalogURL, encoding: .utf8)
        try Self.adding(Self.missingEntries(known: Self.catalogKeys()), to: text).write(
            to: Self.catalogURL, atomically: true, encoding: .utf8)
    }

    /// The catalog entries for every scanned string not in `known`, by key.
    static func missingEntries(known: Set<String>) -> [String: [String: Any]] {
        let plurals = Dictionary(
            formatKeys().compactMap { k in k.one.map { (k.key, $0) } }, uniquingKeysWith: { a, _ in a })
        var out: [String: [String: Any]] = [:]
        for (key, comment) in sourceStrings() where !known.contains(key) {
            var entry: [String: Any] = ["comment": comment, "extractionState": "migrated"]  // no Swift symbols
            if let one = plurals[key] {
                func unit(_ v: String) -> [String: Any] { ["stringUnit": ["state": "translated", "value": v]] }
                entry["localizations"] = ["en": ["variations": ["plural": ["one": unit(one), "other": unit(key)]]]]
            }
            out[key] = entry
        }
        return out
    }

    /// `text`, a catalog as Xcode writes it, with `entries` inserted at the top of its
    /// `strings` in Xcode's layout (`"key" : value`, two-space indents, `/` as `\/`).
    static func adding(_ entries: [String: [String: Any]], to text: String) throws -> String {
        guard !entries.isEmpty else { return text }
        let opening = "  \"strings\" : {\n"
        guard let at = text.range(of: opening) else { throw CocoaError(.fileReadCorruptFile) }
        let empty = text[at.upperBound...].drop { $0 == " " }.hasPrefix("}")
        var lines: [String] = []
        for key in entries.keys.sorted() {
            let object = try JSONSerialization.data(
                withJSONObject: [key: entries[key]!], options: [.prettyPrinted, .sortedKeys])
            // `{ "key" : {…} }`: the inner lines, two spaces deeper.
            let inner = String(decoding: object, as: UTF8.self).split(separator: "\n").dropFirst().dropLast()
            lines.append(inner.map { "  " + $0 }.joined(separator: "\n"))
        }
        let block = lines.joined(separator: ",\n") + (empty ? "\n" : ",\n")
        return text.replacingCharacters(in: at.upperBound..<at.upperBound, with: block)
    }

    /// The writer adds at the top, in Xcode's layout, and keeps the rest byte for byte.
    @Test func catalogWriterOnlyAdds() throws {
        let text = """
            {
              "sourceLanguage" : "en",
              "strings" : {
                "Zebra" : {
                  "comment" : "Kept as it was",
                  "extractionState" : "manual"
                }
              },
              "version" : "1.0"
            }
            """
        let out = try Self.adding(
            ["A/B": ["comment": "New", "extractionState": "migrated"], "Apple": ["comment": "New"]], to: text)
        #expect(out.hasPrefix("{\n  \"sourceLanguage\" : \"en\",\n  \"strings\" : {\n    \"A\\/B\" : {\n"))
        #expect(out.hasSuffix(text.components(separatedBy: "  \"strings\" : {\n")[1]))
        let json = try JSONSerialization.jsonObject(with: Data(out.utf8)) as? [String: Any]
        let strings = json?["strings"] as? [String: [String: String]]
        #expect(strings?.keys.sorted() == ["A/B", "Apple", "Zebra"] && strings?["Apple"]?["comment"] == "New")
        #expect(try Self.adding([:], to: text) == text)
        let none = text.replacingOccurrences(
            of:
                "\"Zebra\" : {\n      \"comment\" : \"Kept as it was\",\n      \"extractionState\" : \"manual\"\n    }\n",
            with: "")
        let one = try Self.adding(["A": ["comment": "New"]], to: none)
        #expect((try JSONSerialization.jsonObject(with: Data(one.utf8)) as? [String: Any])?["strings"] != nil)
    }

    nonisolated static var dir: URL? {
        ProcessInfo.processInfo.environment["NEXUS_SNAPSHOT_DIR"].map { URL(fileURLWithPath: $0) }
    }

    /// For review: Settings and the palette in the pseudo-language.
    @Test(.enabled(if: dir != nil)) func pseudoLanguageSnapshots() async throws {
        Loc.pseudo = true
        defer { Loc.pseudo = false }
        for pane in ["general", "editing", "accessibility"] {
            let w = NSWindow(
                contentRect: CGRect(x: 40, y: 40, width: 1440, height: 900), styleMask: [.titled], backing: .buffered,
                defer: false)
            w.appearance = NSAppearance(named: .aqua)
            w.contentView = NSHostingView(rootView: SettingsView(prefs: .isolated(), availability: .ready, pane: pane))
            w.orderFrontRegardless()
            try await Task.sleep(for: .milliseconds(700), clock: .suspending)
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            p.arguments = [
                "-x", "-o", "-l", "\(w.windowNumber)", Self.dir!.appendingPathComponent("m10-pseudo-\(pane).png").path,
            ]
            try? p.run()
            p.waitUntilExit()
            w.orderOut(nil)
        }
    }
}
