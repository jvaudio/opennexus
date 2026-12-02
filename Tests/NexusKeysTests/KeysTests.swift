import Testing

@testable import NexusKeys

@Suite struct KeyRegistryTests {
    let registry = CommandRegistry.standard

    /// No two commands with overlapping scopes may share a chord, in any profile.
    @Test(arguments: KeyProfile.all)
    func noConflictsPerScope(profile: KeyProfile) {
        let conflicts = registry.conflicts(profile: profile)
        #expect(conflicts.isEmpty, "\(profile.name): \(conflicts)")
    }

    @Test func commandIDsAreUnique() {
        #expect(Set(registry.ids).count == registry.ids.count)
    }

    @Test(arguments: KeyProfile.all)
    func defaultsAvoidMacOSShortcuts(profile: KeyProfile) {
        for c in registry.commands {
            for chord in registry.bindings(for: c.id, profile: profile) {
                #expect(
                    SystemShortcuts.reserved[chord] == nil,
                    "\(c.id) uses \(chord) (\(SystemShortcuts.reserved[chord] ?? ""))")
            }
        }
    }

    /// OPN-54: the iPad's and the iPhone's system shortcuts are all ones the Mac keeps too,
    /// so no profile's defaults take them either.
    @Test func iPadAndIPhoneShortcutsAreTheMacsToo() {
        #expect(!SystemShortcuts.reservedOnIPad.isEmpty)
        #expect(SystemShortcuts.reservedOnIPad.keys.allSatisfy { SystemShortcuts.reserved[$0] != nil })
        #expect(Set(SystemShortcuts.reservedOnIPhone.keys).isSubset(of: SystemShortcuts.reservedOnIPad.keys))
        #expect(SystemShortcuts.reservedOnIPhone[KeyChord([.command], .space)] == "Spotlight")
        // The iPhone has no windows: it keeps the iPad's shortcuts except ⌘W and ⌘M.
        let w = KeyChord([.command], .character("w"))
        let m = KeyChord([.command], .character("m"))
        #expect(SystemShortcuts.reservedOnIPad[w] != nil && SystemShortcuts.reservedOnIPad[m] != nil)
        #expect(SystemShortcuts.reservedOnIPhone[w] == nil && SystemShortcuts.reservedOnIPhone[m] == nil)
        #expect(
            Set(SystemShortcuts.reservedOnIPhone.keys)
                == Set(SystemShortcuts.reservedOnIPad.keys).subtracting([w, m]))
    }

    @Test func xmindKeysUnchanged() {
        func key(_ id: CommandID) -> String? { registry.primaryBinding(for: id)?.glyphs }
        #expect(key(.addChild) == "⇥")
        #expect(key(.addSiblingAfter) == "↩")
        #expect(key(.addSiblingBefore) == "⇧↩")
        #expect(key(.addParent) == "⌘↩")
        #expect(key(.addFloating) == "⌥⌘↩")
        #expect(key(.fold) == "⌘/")
        #expect(key(.connect) == "⇧⌘L")
        #expect(key(.label) == "⇧⌘T")
        #expect(key(.aiGhosts) == "⌥Space")
        #expect(key(.convert) == "⌥⌘T")
        #expect(key(.cycleNodeStyle) == "⌥⌘S")
        #expect(key(.navigationTab(1)) == "⌃⌘1")
        #expect(key(.newCanvasFromTopic) == "⌥⌘N")
    }

    @Test func hyperBindingsMatchBrief() {
        let expected: [(CommandID, String)] = [
            (.connect, "✦C"), (.label, "✦L"), (.aiGhosts, "✦Space"), (.aiPrompt, "✦A"), (.aiPanel, "✦J"),
            (.convert, "✦T"), (.structure(1), "✦1"), (.present, "✦P"), (.focusBranch, "✦F"), (.palette, "✦K"),
            (.quickCapture, "✦N"),
        ]
        for (id, glyph) in expected {
            #expect(registry[id]?.hyper?.glyphs == glyph, "\(id)")
        }
    }

    @Test func hyperFirstPromotesHyper() {
        #expect(registry.primaryBinding(for: .connect, profile: .hyperFirst)?.glyphs == "✦C")
        #expect(registry.primaryBinding(for: .connect, profile: .openNexus)?.glyphs == "⇧⌘L")
    }

    @Test func lookupResolvesScopes() {
        let tab = KeyChord([], .tab)
        #expect(registry.command(for: tab, in: .canvas) == .addChild)
        #expect(registry.command(for: tab, in: .editor) == .commitAndAddChild)
        #expect(registry.command(for: KeyChord([.command], .character("f")), in: .editor) == .find)
        #expect(registry.command(for: KeyChord([.command], .character("k")), in: .canvas) == .palette)
        #expect(registry.command(for: KeyChord([.command], .character("k")), in: .editor) == .editorLink)
    }

    @Test func conflictDetectionFindsClashes() {
        let custom: [CommandID: [KeyChord]] = [.quickJump: [KeyChord("shift+cmd+k")!]]
        let conflicts = registry.conflicts(custom: custom)
        #expect(conflicts.contains { Set([$0.first, $0.second]) == Set([.quickJump, .hyperlink]) })
        #expect(registry.owner(of: KeyChord("shift+cmd+k")!, scope: .global, excluding: .quickJump) == .hyperlink)
    }

    @Test func chordParsingAndGlyphs() {
        #expect(KeyChord("cmd+shift+l")?.glyphs == "⇧⌘L")
        #expect(KeyChord("ctrl+opt+shift+cmd+c")?.glyphs == "✦C")
        #expect(KeyChord("opt+cmd+up")?.glyphs == "⌥⌘↑")
        #expect(KeyChord("ctrl+shift+return")?.glyphs == "⌃⇧↩")
        #expect(KeyChord("cmd+shift+l")?.spec == "shift+cmd+l")
        #expect(KeyChord("nonsense+key") == nil)
        for c in registry.commands {
            for chord in c.keys + [c.hyper].compactMap({ $0 }) {
                #expect(KeyChord(chord.spec) == chord, "\(chord.spec) does not round-trip")
            }
        }
    }

    @Test func vimProfileTurnsOffTypingReplaces() {
        #expect(!KeyProfile.vim.typingReplacesSelection)
        #expect(registry.command(for: KeyChord("j")!, in: .canvas, profile: .vim) == .selectDown)
        #expect(registry.command(for: KeyChord("j")!, in: .canvas, profile: .openNexus) == nil)
    }

    /// OPN-57: the Xmind key profile is the default one, with Xmind's keys and the Xmind
    /// alias set (D11); "xmind" names it, and an unknown id falls back to the default.
    @Test func xmindProfileIsTheDefaultWithItsAliases() {
        #expect(KeyProfile.xmind == .openNexus)
        #expect(KeyProfile.named("xmind") == .xmind && KeyProfile.named("opennexus") == .xmind)
        #expect(KeyProfile.named("vim") == .vim && KeyProfile.named("nonsense") == .openNexus)
        var custom = KeyCustomization()
        custom.profile = "xmind"
        #expect(custom.keyProfile == .xmind)
        #expect(registry.command(for: KeyChord("tab")!, in: .canvas, profile: .xmind) == .addChild)
        #expect(registry.command(for: KeyChord("return")!, in: .canvas, profile: .xmind) == .addSiblingAfter)
        #expect(registry.command(for: KeyChord("cmd+r")!, in: .canvas, profile: .xmind) == .connect)
        #expect(registry.command(for: KeyChord("cmd+delete")!, in: .canvas, profile: .xmind) == .deleteKeepChildren)
        #expect(registry.command(for: KeyChord("cmd+;")!, in: .canvas, profile: .xmind) == .focusBranch)
    }
}
