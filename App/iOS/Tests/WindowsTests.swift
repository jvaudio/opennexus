import Foundation
import NexusAI
import NexusCore
import NexusFormat
import NexusInterchange
import NexusKeys
import Observation
import SwiftUI
import Testing
import UIKit

@testable import NexusCanvas
@testable import NexusTouch
@testable import OpenNexus

extension HostedTests {
    /// OPN-305, D731: a file open in one window isn't opened in a second. Which window has a
    /// file is `OpenFiles`' rule, tested on the Mac; these check that `TouchScene` follows it.
    /// Bringing the other window forward is the system's, and a person's to check.
    @MainActor
    @Suite(.serialized) struct WindowsTests {
        @Test func aFileOpenInAnotherWindowIsNotOpenedAgain() async throws {
            let folder = FileManager.default.temporaryDirectory.appending(path: "windows-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let link = folder.deletingLastPathComponent().appending(path: folder.lastPathComponent + "-link")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
            let url = folder.appending(path: "Plan.nexus")
            try NexusPackage.write(nodeStyleSampleDocument(theme: "classic", style: "soft"), to: url)

            let (first, second) = (TouchScene(), TouchScene())
            // Asked again before the first is on screen, and by another spelling of the path.
            let opening = first.open(url)
            var reached: TouchDocumentModel?
            #expect(second.open(link.appending(path: "Plan.nexus")) { reached = $0 } == nil)
            await opening?.value
            let m = try #require(first.document)
            #expect(reached === m, "what the second was asked to show, the first shows")
            #expect(second.document == nil && second.notice?.text.contains("Plan") == true)

            // Once the first lets the file go, the second may have it.
            m.close()
            await second.open(url)?.value
            #expect(second.document != nil)
            await second.document?.document.close()
        }

        /// D784: a window that has gone saves and closes its document, and lets the file go.
        @Test func aGoneWindowClosesItsDocument() async throws {
            let url = FileManager.default.temporaryDirectory.appending(path: "gone-\(UUID().uuidString).nexus")
            try NexusPackage.write(nodeStyleSampleDocument(theme: "classic", style: "soft"), to: url)
            let scene = TouchScene()
            await scene.open(url)?.value
            let m = try #require(scene.document)
            m.controller.select(m.controller.canvas.root)
            m.controller.beginEditing(replacingWith: "")
            m.controller.editorTextDidChange("Typed just before")
            let (closing, closed) = AsyncStream<Void>.makeStream()
            let watch = NotificationCenter.default.addObserver(
                forName: UIDocument.stateChangedNotification, object: m.document, queue: .main
            ) { _ in
                MainActor.assumeIsolated {
                    if m.document.documentState.contains(.closed) { closed.finish() }
                }
            }
            TouchScene.windows.windowGone(scene)
            #expect(scene.document == nil && scene.heldFiles.isEmpty)
            for await _ in closing {}
            NotificationCenter.default.removeObserver(watch)
            let c = try #require(try NexusPackage.read(from: url).orderedCanvases.first)
            #expect(c.nodes[c.root]?.text == "Typed just before")
        }

        /// Why a close has to count the edit itself: `UIDocument` hears of one only when its undo
        /// group closes, at the end of the turn.
        @Test func anEditIsntCountedUntilItsTurnEnds() async throws {
            let (scene, m, _) = try await typing()
            m.controller.commitEdit()
            #expect(m.controller.canvas.nodes[m.controller.canvas.root]?.text == "Typed just before")
            #expect(!m.document.hasUnsavedChanges)
            #expect((m.document.undoManager?.groupingLevel ?? 0) > 0, "the edit's group is still open")
            let closed = closing(of: m)
            m.close()
            for await _ in closed {}
            #expect(scene.document == nil)
        }

        enum Way: String, CaseIterable {
            case closeButton, anotherFileOpened, askedForByAnotherWindow
        }

        /// D784: text still being typed is in the file, however its map closes.
        /// `aGoneWindowClosesItsDocument` is the window the system let go.
        @Test(arguments: Way.allCases) func textBeingTypedIsSaved(_ way: Way) async throws {
            let (scene, m, url) = try await typing()
            let closed = closing(of: m)
            let second = TouchScene()
            switch way {
            case .closeButton: m.close()
            case .anotherFileOpened:
                let other = try map("other")
                await scene.open(other)?.value
                #expect(scene.document?.document.fileURL == other)
            case .askedForByAnotherWindow:
                // Closed by the system, and its word of that hasn't come.
                scene.windowScene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
                scene.windowScene = nil
                #expect(!scene.isConnected)
                await second.open(url)?.value
                #expect(second.document != nil && scene.document == nil)
            }
            for await _ in closed {}
            await scene.document?.document.close()
            await second.document?.document.close()
            #expect(try centralTopic(url) == "Typed just before", "\(way.rawValue)")
        }

        /// The app goes to the background, where the system may discard it: the file has the text
        /// by then, and the map is still open.
        @Test func textBeingTypedIsSavedInTheBackground() async throws {
            let (scene, m, url) = try await typing()
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                scene.enteredBackground { c.resume() }
            }
            #expect(try centralTopic(url) == "Typed just before")
            #expect(scene.document === m)
            await m.document.close()
        }

        /// A map on disk whose central topic is "Launch plan".
        func map(_ name: String) throws -> URL {
            let url = FileManager.default.temporaryDirectory.appending(path: "\(name)-\(UUID().uuidString).nexus")
            try NexusPackage.write(nodeStyleSampleDocument(theme: "classic", style: "soft"), to: url)
            return url
        }

        /// A window with a map open and its central topic being typed.
        func typing() async throws -> (TouchScene, TouchDocumentModel, URL) {
            let url = try map("typing")
            let scene = TouchScene()
            await scene.open(url)?.value
            let m = try #require(scene.document)
            m.controller.select(m.controller.canvas.root)
            m.controller.beginEditing(replacingWith: "")
            m.controller.editorTextDidChange("Typed just before")
            return (scene, m, url)
        }

        /// Ends when the document has closed. Asked for before it's told to.
        func closing(of m: TouchDocumentModel) -> AsyncStream<Void> {
            let (stream, closed) = AsyncStream<Void>.makeStream()
            _ = NotificationCenter.default.addObserver(
                forName: UIDocument.stateChangedNotification, object: m.document, queue: .main
            ) { [weak m] _ in
                MainActor.assumeIsolated {
                    if m?.document.documentState.contains(.closed) == true { closed.finish() }
                }
            }
            return stream
        }

        func centralTopic(_ url: URL) throws -> String? {
            let c = try #require(try NexusPackage.read(from: url).orderedCanvases.first)
            return c.nodes[c.root]?.text
        }

        /// D784: an import that ends after the person opened another map doesn't replace it.
        @Test func anImportThatLandsLateIsSavedAside() async throws {
            let url = FileManager.default.temporaryDirectory.appending(path: "current-\(UUID().uuidString).nexus")
            try NexusPackage.write(nodeStyleSampleDocument(theme: "classic", style: "soft"), to: url)
            let scene = TouchScene()
            let reading = scene.importFile(XmindHomeTests.fixtures.appending(path: "outline.opml"))
            #expect(scene.imports.count == 1)
            let opening = scene.open(url)
            await reading.value
            await scene.landing?.value
            await opening?.value
            #expect(scene.imports.isEmpty)
            #expect(scene.document?.document.fileURL == url)
            let saved = try #require(scene.library.recents.first { $0.lastPathComponent.hasPrefix("outline") })
            await scene.document?.document.close()
            try? FileManager.default.removeItem(at: saved)
        }

        // MARK: OPN-382 and the popovers

        enum Popover: String, CaseIterable { case note, legend }

        /// Text typed in the note's or the legend's popover is in the file when the window goes, or
        /// the app leaves the screen, with the popover still open. The popover is the app's own
        /// view, typed in as the keyboard does.
        @Test(arguments: Popover.allCases, [false, true])
        func textInAPopoverIsSaved(_ popover: Popover, _ inTheBackground: Bool) async throws {
            var doc = nodeStyleSampleDocument(theme: "classic", style: "soft")
            let root = try #require(doc.canvases["c1"]?.root)
            doc.canvases["c1"]?.nodes[root]?.markers = ["flag-red"]
            let url = FileManager.default.temporaryDirectory.appending(path: "popover-\(UUID().uuidString).nexus")
            try NexusPackage.write(doc, to: url)
            let scene = TouchScene()
            await scene.open(url)?.value
            let m = try #require(scene.document)

            let ws = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let front = ws.keyWindow
            let window = UIWindow(windowScene: ws)
            let request: CanvasRequest = popover == .note ? .note(root) : .legend
            window.rootViewController = UIHostingController(
                rootView: CanvasRequestView(controller: m.controller, request: request) {})
            window.makeKeyAndVisible()
            defer {
                window.isHidden = true
                front?.makeKey()
            }
            window.layoutIfNeeded()
            let field = try #require(
                popover == .note ? first(UITextView.self, in: window) : first(UITextField.self, in: window),
                "the \(popover.rawValue)'s field")
            #expect(field.becomeFirstResponder())
            (field as? any UITextInput)?.insertText("Typed in a popover")

            if inTheBackground {
                await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                    scene.enteredBackground { c.resume() }
                }
            } else {
                let closed = closing(of: m)
                TouchScene.windows.windowGone(scene)
                for await _ in closed {}
            }
            let c = try #require(try NexusPackage.read(from: url).canvases["c1"])
            let saved = popover == .note ? c.nodes[root]?.note?.text : c.legend?.markers["flag-red"]
            #expect(saved == "Typed in a popover")
            if inTheBackground { await m.document.close() }
        }

        /// The first view of a kind under `view`, itself included.
        func first(_ kind: UIView.Type, in view: UIView) -> UIView? {
            if view.isKind(of: kind) { return view }
            for v in view.subviews { if let found = first(kind, in: v) { return found } }
            return nil
        }

        /// Someone else's change takes away the topic being typed in: the editor closes and the
        /// text is there to copy. A folded copy canvas in a session is `KeptTextTests`', on the Mac.
        @Test func textWhoseTopicWasRemovedIsKeptToCopy() async throws {
            let (_, m, _) = try await typing()
            let c = m.controller
            let id = try #require(c.canvas.nodes.first { $0.value.text == "Pricing" }?.key)
            c.commitEdit()
            c.beginEditing(id)
            c.editorTextDidChange("Pricing in detail")
            var e = CanvasEditor(c.canvas)
            try e.delete([id])
            m.document.store.applyRemote(e.patch(actionName: ""))
            #expect(c.mode == .select && c.keptTexts == ["Pricing in detail"])
            c.closeKeptTexts()
            await m.document.close()
        }

        // MARK: OPN-171

        /// How often the request that waited for the sheet was made, or given up.
        @MainActor final class Answers {
            var sent = 0
            var refused = 0
        }

        /// The sheet that asks before AI requests go to a cloud provider is seen, and has the
        /// keyboard, in every view of the iPad and the iPhone; ⌘↩ then sends. Under something that
        /// covers the screen it can't be seen, so nothing is asked. The iPhone's AI panel comes up
        /// over the screen: the sheet moves to it.
        @Test(arguments: [false, true]) func theConsentSheetIsSeenInEveryView(_ compact: Bool) async throws {
            let scene = TouchScene()
            await scene.open(try map("consent"))?.value
            let m = try #require(scene.document)
            let c = m.controller
            let (places, placed) = AsyncStream<Void>.makeStream()
            c.onConsentPlace = { placed.yield() }
            func wait(_ until: () -> Bool) async {
                if until() { return }
                for await _ in places where until() { return }
            }

            let ws = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let front = ws.keyWindow
            let window = UIWindow(windowScene: ws)
            let root = UIHostingController(
                rootView: TouchDocumentScreen(model: m).environment(
                    \.horizontalSizeClass, compact ? .compact : .regular))
            window.rootViewController = root
            window.makeKeyAndVisible()
            defer {
                window.isHidden = true
                front?.makeKey()
            }
            window.layoutIfNeeded()
            await wait { c.consentHosts.contains { $0.host?.canShow == true } }

            let answers = Answers()
            func ask() -> Bool {
                c.raiseConsent(
                    AIConsentAsk(provider: "openai", name: "OpenAI", host: "api.openai.com"),
                    for: AIHeldRequest(
                        canvas: c.canvasID, topic: c.canvas.root, again: { _ in answers.sent += 1 },
                        refused: { _, _ in answers.refused += 1 }))
            }
            let modes: [CanvasViewMode] = compact ? [.outline, .canvas] : [.canvas, .outline, .split, .gantt]
            for (i, mode) in modes.enumerated() {
                m.setViewMode(mode)
                window.layoutIfNeeded()
                #expect(ask(), "\(mode)")
                let host = try #require(c.consentShowing, "\(mode)")
                #expect(host.holdsFocus, "\(mode)")
                let since = try #require(host.focusedAt, "\(mode)")
                // Pressed as the sheet came up: meant for the map.
                #expect(host.press(KeyChord([.command], .return), at: since, isRepeat: false))
                #expect(host.press(KeyChord([.command], .return), at: since + 5, isRepeat: true))
                #expect(answers.sent == i && c.aiConsent != nil, "\(mode)")
                #expect(host.press(KeyChord([.command], .return), at: since + 1, isRepeat: false))
                #expect(answers.sent == i + 1 && c.aiConsent == nil, "\(mode)")
            }

            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                root.present(UIViewController(), animated: false) { done.resume() }
            }
            #expect(!ask() && c.aiConsent == nil && answers.sent == modes.count, "covered")
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                root.dismiss(animated: false) { done.resume() }
            }

            if compact {
                #expect(ask())
                let screen = try #require(c.consentShowing)
                c.aiPanelVisible = true
                await wait { c.consentShowing.map { $0 !== screen } ?? false }
                #expect(c.consentShowing?.holdsFocus == true && c.aiConsent != nil)
                _ = c.consentShowing?.press(KeyChord([], .escape), at: 0, isRepeat: false)
                #expect(answers.refused == 1 && c.aiConsent == nil)
            }
            c.onConsentPlace = nil
            await m.document.close()
        }

        /// The key as `pressesBegan` hands it on, with the press's own stamp (a `UIPress` can't be made
        /// here). One stamped before the sheet had the keyboard agrees to nothing.
        @Test func aKeyPressedBeforeTheConsentSheetDoesntAgree() async throws {
            let scene = TouchScene()
            await scene.open(try map("press"))?.value
            let m = try #require(scene.document)
            let c = m.controller
            let ws = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let front = ws.keyWindow
            let window = UIWindow(windowScene: ws)
            let root = UIViewController()
            window.rootViewController = root
            let host = AIConsentHost(controller: c)
            host.frame = window.bounds
            root.view.addSubview(host)
            window.makeKeyAndVisible()
            defer {
                window.isHidden = true
                front?.makeKey()
            }
            let answers = Answers()
            #expect(
                c.raiseConsent(
                    AIConsentAsk(provider: "openai", name: "OpenAI", host: "api.openai.com"),
                    for: AIHeldRequest(
                        canvas: c.canvasID, topic: c.canvas.root, again: { _ in answers.sent += 1 },
                        refused: { _, _ in answers.refused += 1 })))
            let since = try #require(host.focusedAt)
            for time in [since - 1, since] {
                #expect(host.press(KeyChord([.command], .return), at: time, isRepeat: false))
                #expect(answers.sent == 0 && c.aiConsent != nil)
            }
            #expect(host.press(KeyChord([.command], .return), at: since + 1, isRepeat: false))
            #expect(answers.sent == 1 && c.aiConsent == nil)
            await m.document.close()
        }

        /// What AI says is there in words in every view of the iPad and the iPhone, whose canvas has the
        /// toast and the ideas and nowhere the notice.
        @Test(arguments: [CanvasViewMode.canvas, .outline, .split, .gantt])
        func whatAISaysIsSeenInEveryView(_ mode: CanvasViewMode) async throws {
            let scene = TouchScene()
            await scene.open(try map("said"))?.value
            let m = try #require(scene.document)
            let c = m.controller
            m.setViewMode(mode)
            func height(_ place: AIMessagesView.Place) -> CGFloat {
                UIHostingController(rootView: AIMessagesView(controller: c, place: place))
                    .sizeThatFits(in: CGSize(width: 390, height: 800)).height
            }
            let away = mode == .outline || mode == .gantt
            let (none, noneInPanel) = (height(.window), height(.panelSheet))
            c.useScriptedAI(ScriptedEngine())
            c.requestGhosts()
            #expect((c.ghosts != nil) && (height(.window) > none) == away, "ideas")
            c.dismissGhosts()
            c.aiNotice = "Can’t run"
            #expect(height(.window) > none && height(.panelSheet) > noneInPanel, "the notice")
            c.dismissAINotice()
            c.showToast("Refused")
            #expect((height(.window) > none) == away && height(.panelSheet) > noneInPanel, "a refusal")

            // Sealed by its password, nothing of it stays, over any view or the panel.
            c.requestGhosts()
            c.aiNotice = "Can’t run"
            m.document.store.seal(showing: .blank())
            #expect(c.ghosts == nil && c.toast == nil && c.aiNotice == nil)
            #expect(height(.window) == none && height(.panelSheet) == noneInPanel, "sealed")
            await m.document.close()
        }

        /// Locked during Record to Map: the microphone is released, nothing of it is in the map, and that's
        /// said over every view and over the iPhone's panel, but not over Present.
        @Test func aLockStopsARecording() async throws {
            let scene = TouchScene()
            await scene.open(try map("recorded"))?.value
            let m = try #require(scene.document)
            let c = m.controller
            func height(_ place: AIMessagesView.Place) -> CGFloat {
                UIHostingController(rootView: AIMessagesView(controller: c, place: place))
                    .sizeThatFits(in: CGSize(width: 390, height: 800)).height
            }
            let (none, noneInPanel) = (height(.window), height(.panelSheet))
            let microphone = Microphone()
            c.mediaAI.recorder = { microphone }
            c.aiSheet = .record
            await c.startRecording()?.value
            #expect(microphone.open && c.isRecording)
            let locked = DocumentModel.blank()
            m.document.store.seal(showing: locked)
            #expect(!microphone.open && !c.isRecording && c.aiSheet == nil)
            #expect(m.document.store.model == locked)
            #expect(height(.window) > none && height(.panelSheet) > noneInPanel)
            c.present = PresentState(index: 0)
            #expect(height(.window) == none && height(.panelSheet) == noneInPanel)
            c.present = nil
            #expect(height(.window) > none)
            await m.document.close()
        }

        /// Undo and Redo (⌘Z, ⇧⌘Z) find nothing in a locked map, nor after its password opened it again
        /// (D921): it locks when the file it reads again was encrypted elsewhere.
        @Test(arguments: [false, true]) func aLockForgetsUndoAndRedo(_ undone: Bool) async throws {
            let scene = TouchScene()
            await scene.open(try map("steps"))?.value
            let m = try #require(scene.document)
            let (store, manager) = (m.document.store, try #require(m.document.undoManager))
            let count = store.model.canvases.count
            m.controller.addCanvas(NexusCore.Canvas(id: "c9", title: "Translated", rootText: "Translated"))
            // As the end of the turn does.
            while manager.groupingLevel > 0 { manager.endUndoGrouping() }
            #expect(store.model.canvases.count == count + 1 && manager.canUndo)
            if undone {
                #expect(m.undoOrRedo(.undo) && store.model.canvases.count == count && manager.canRedo)
            }
            let key = PackageCrypto.derive(password: "elsewhere", info: PackageCrypto.newInfo(hint: nil))
            let files = try PackageCrypto.encrypt(NexusPackage.files(for: store.model), with: key)
            try m.document.loadOnMain(NexusPackage.directoryWrapper(from: files))
            let locked = store.model
            #expect(m.document.lockedFiles != nil && locked.canvasOrder == ["c1"])
            #expect(!m.undoOrRedo(.undo) && !m.undoOrRedo(.redo) && !manager.canUndo && !manager.canRedo)
            #expect(store.model == locked)
            try m.document.unlock(password: "elsewhere")
            #expect(store.model.canvases.count == (undone ? count : count + 1))
            #expect(!m.undoOrRedo(.undo) && !m.undoOrRedo(.redo))
            await m.document.close()
        }

        /// What shows a locked map's content besides the map goes: the attachment in Quick Look, whose file
        /// isn't encrypted, and the questions about a canvas by its name.
        @Test func aLockClosesWhatShowsTheContent() async throws {
            let scene = TouchScene()
            await scene.open(try map("shown"))?.value
            let m = try #require(scene.document)
            let (c, store) = (m.controller, m.document.store)
            let root = c.canvas.root
            let name = c.storeAsset(Data("The merger".utf8), ext: "txt")
            _ = c.perform("Attach") { e in
                e.update(root) { $0.attachments.append(AssetRef(asset: name, name: "M.txt")) }
            }
            m.handle(.attachment(root, 0))
            let shown = try #require(m.quickLook)
            #expect(FileManager.default.fileExists(atPath: shown.path(percentEncoded: false)))
            m.renaming = "c1"
            m.confirmingDelete = "c1"
            let key = PackageCrypto.derive(password: "elsewhere", info: PackageCrypto.newInfo(hint: nil))
            let files = try PackageCrypto.encrypt(NexusPackage.files(for: store.model), with: key)
            try m.document.loadOnMain(NexusPackage.directoryWrapper(from: files))
            #expect(store.isLocked && m.quickLook == nil && m.renaming == nil && m.confirmingDelete == nil)
            #expect(!FileManager.default.fileExists(atPath: shown.path(percentEncoded: false)))
            await m.document.close()
        }

        /// The map in the file at `url`, as another device saves it with its AI lock turned on and this password.
        func lockElsewhere(_ url: URL, _ key: PackageCrypto.Key) throws {
            var doc = nodeStyleSampleDocument(theme: "classic", style: "soft")
            doc.canvases["c1"]?.title = "Changed elsewhere"
            doc.aiLocalOnly = true
            let files = try PackageCrypto.encrypt(NexusPackage.files(for: doc), with: key)
            try FileManager.default.removeItem(at: url)
            try NexusPackage.directoryWrapper(from: files).write(to: url, options: .atomic, originalContentsURL: nil)
        }

        func save(_ m: TouchDocumentModel) async -> Bool {
            await withCheckedContinuation { done in
                m.document.save(to: m.document.fileURL, for: .forOverwriting) { done.resume(returning: $0) }
            }
        }

        /// OPN-514: the file gains the AI lock while the map waits for its password, whether word of that came
        /// or not. A save puts no older file back meanwhile. Opened, the map is what the file holds, lock and
        /// all, and was at no moment free to use the cloud.
        @Test(arguments: [true, false]) func aLockGainedWhileLockedIsThereAtTheUnlock(_ told: Bool) async throws {
            let url = try map("waiting")
            let key = PackageCrypto.derive(password: "elsewhere", info: PackageCrypto.newInfo(hint: nil))
            let plain = try PackageCrypto.encrypt(NexusPackage.files(for: NexusPackage.read(from: url)), with: key)
            try FileManager.default.removeItem(at: url)
            try NexusPackage.directoryWrapper(from: plain).write(to: url, options: .atomic, originalContentsURL: nil)
            let scene = TouchScene()
            await scene.open(url)?.value
            let m = try #require(scene.document)
            #expect(m.document.store.isLocked && m.needsPassword)
            try lockElsewhere(url, key)
            if told { m.document.mergeFromDisk() }
            #expect(await save(m))
            var seen: [Bool?] = []
            m.document.store.ai.onPublish = { seen.append($0) }
            #expect(m.unlock("elsewhere", remember: false))
            let store = m.document.store
            #expect(!seen.contains(false) && store.model.aiLocalOnly && !store.ai.allowsCloud)
            #expect(store.model.canvases["c1"]?.title == "Changed elsewhere" && store.saveRefusal == nil)
            await m.document.close()
        }

        /// A map that locks as its file is read again leaves nothing of what it held in memory, and a save of it
        /// once its file is gone says that nothing was saved.
        @Test func aLockedMapKeepsNothingAndSaysItWasntSaved() async throws {
            let url = try map("emptied")
            let scene = TouchScene()
            await scene.open(url)?.value
            let m = try #require(scene.document)
            #expect(m.document.diskBase != nil)
            let key = PackageCrypto.derive(password: "elsewhere", info: PackageCrypto.newInfo(hint: nil))
            try lockElsewhere(url, key)
            let files = NexusPackage.flatten(try FileWrapper(url: url, options: [.immediate]))
            try m.document.loadOnMain(NexusPackage.directoryWrapper(from: files))
            #expect(m.document.store.isLocked && m.document.diskBase == nil && m.needsPassword)
            // Read once more, it's still a map in a window, whose password is asked for.
            m.needsPassword = false
            try m.document.loadOnMain(NexusPackage.directoryWrapper(from: files))
            #expect(m.document.store.isLocked && m.needsPassword)
            try FileManager.default.removeItem(at: url)
            m.document.updateChangeCount(.done)
            #expect(await !save(m))
            #expect(m.error != nil && m.document.hasUnsavedChanges)
            #expect(!FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))
            m.error = nil
            #expect(m.unlock("elsewhere", remember: false))
            #expect(m.document.diskBase?.canvases["c1"]?.title == "Changed elsewhere")
            await m.document.close()
        }

        /// A map that was just made here is encrypted elsewhere, and read again: it locks in its window, and its
        /// password is asked for.
        @Test func aMapMadeHereLocksInItsWindow() async throws {
            let url = FileManager.default.temporaryDirectory.appending(path: "made-\(UUID().uuidString).nexus")
            let made = try await TouchDocument.create(
                at: url, model: nodeStyleSampleDocument(theme: "classic", style: "soft"))
            let m = TouchDocumentModel(document: made)
            let key = PackageCrypto.derive(password: "elsewhere", info: PackageCrypto.newInfo(hint: nil))
            try lockElsewhere(url, key)
            try made.loadOnMain(try FileWrapper(url: url, options: [.immediate]))
            #expect(made.store.isLocked && m.needsPassword && made.store.model.canvases["c1"]?.title == "Locked")
            #expect(m.unlock("elsewhere", remember: false))
            #expect(made.store.model.canvases["c1"]?.title == "Changed elsewhere")
            await made.close()
        }

        /// A topic is saved, and deleted before word of the save's end came; another device changed the file it
        /// wrote. The merge waits for that word: the topic doesn't come back, and what was changed is here.
        @Test func aMergeWaitsForTheSaveUnderWay() async throws {
            let url = try map("waits")
            let scene = TouchScene()
            await scene.open(url)?.value
            let m = try #require(scene.document)
            let (document, store) = (m.document, m.document.store)
            let before = Set(m.controller.canvas.nodes.keys)
            _ = m.controller.perform("Add") { e in _ = try? e.addChild(of: e.canvas.root, text: "Added") }
            let topic = try #require(m.controller.canvas.nodes.keys.first { !before.contains($0) })
            let save = document.saves.begin()
            _ = try document.contentsOnMain()
            document.saves.called(save)
            var theirs = store.model
            theirs.canvases["c1"]?.title = "Changed elsewhere"
            theirs.aiLocalOnly = true
            try FileManager.default.removeItem(at: url)
            try NexusPackage.write(theirs, to: url)
            _ = m.controller.perform("Delete") { e in _ = try? e.delete([topic]) }
            document.mergeFromDisk()
            #expect(store.model.canvases["c1"]?.title != "Changed elsewhere" && !store.ai.allowsCloud)
            document.ended(save, ok: true)
            #expect(store.model.canvases["c1"]?.nodes[topic] == nil && store.model.aiLocalOnly)
            #expect(store.model.canvases["c1"]?.title == "Changed elsewhere" && store.saveRefusal == nil)
            await document.close()
        }

        /// The file was changed elsewhere, is in iCloud only, and can't be downloaded: closing the map asks, as its
        /// edits would be lost. Once the file is here, the save has both.
        @Test func aMapWhoseFileCantBeDownloadedAsksBeforeItCloses() async throws {
            struct Offline: Error {}
            let url = try map("cloud")
            let scene = TouchScene()
            await scene.open(url)?.value
            let m = try #require(scene.document)
            let store = m.document.store
            store.commitDocument("Edit", focus: "c1") {
                $0.canvases["c9"] = NexusCore.Canvas(id: "c9", title: "Edited here", rootText: "Edited here")
                $0.canvasOrder.append("c9")
            }
            var theirs = try NexusPackage.read(from: url)
            theirs.canvases["c1"]?.title = "Changed elsewhere"
            theirs.aiLocalOnly = true
            try FileManager.default.removeItem(at: url)
            try NexusPackage.write(theirs, to: url)
            store.isInCloudOnly = { _ in true }
            store.download = { _ in throw Offline() }
            m.document.mergeFromDisk()
            m.document.updateChangeCount(.done)
            #expect(await !save(m) && !store.ai.allowsCloud)
            m.askToClose()
            #expect(m.needsFilePassword && scene.document === m)
            #expect(store.saveRefusal?.contains("iCloud") == true)
            m.needsFilePassword = false
            store.isInCloudOnly = { _ in false }
            #expect(await save(m))
            let saved = try NexusPackage.read(from: url)
            #expect(saved.aiLocalOnly && saved.canvases["c9"] != nil)
            #expect(saved.canvases["c1"]?.title == "Changed elsewhere")
            await m.document.close()
        }

        /// The map's files come one by one from a device that turned on its lock and changed a canvas, the manifest
        /// last: the canvas is never here without the lock (OPN-548).
        @Test func aPausedWritersCanvasBringsItsLock() async throws {
            let url = try map("paused")
            let scene = TouchScene()
            await scene.open(url)?.value
            let m = try #require(scene.document)
            var theirs = try NexusPackage.read(from: url)
            theirs.canvases["c1"]?.title = "Changed elsewhere"
            theirs.aiLocalOnly = true
            let files = NexusPackage.files(for: theirs)
            for name in ["canvases/c1.json", "manifest.json"] {
                try #require(files[name]).write(to: url.appending(path: name))
                m.document.mergeFromDisk()
                let store = m.document.store
                #expect(store.model.canvases["c1"]?.title == "Changed elsewhere")
                #expect(store.model.aiLocalOnly && !store.ai.allowsCloud)
            }
            #expect(await save(m))
            #expect(try NexusPackage.read(from: url).aiLocalOnly)
            await m.document.close()
        }

        /// Something keeps changing the map's file, so its edits can't be saved: closing the map, or opening another
        /// in its place, asks, whether that began just now or a while ago. Once it's left alone, the save has both.
        @Test(arguments: [1, 12], [true, false])
        func aMapWhoseFileKeepsChangingAsksBeforeItCloses(_ seconds: Int, _ closes: Bool) async throws {
            let url = try map("restless")
            let scene = TouchScene()
            await scene.open(url)?.value
            let m = try #require(scene.document)
            let store = m.document.store
            let start = ContinuousClock.now
            var passed = 0
            store.clock = { start + .seconds(passed) }
            store.commitDocument("Edit", focus: "c1") {
                $0.canvases["c9"] = NexusCore.Canvas(id: "c9", title: "Edited here", rootText: "Edited here")
                $0.canvasOrder.append("c9")
            }
            m.document.updateChangeCount(.done)
            var theirs = try NexusPackage.read(from: url)
            var n = 0
            store.onRead = {
                n += 1
                theirs.canvases["c1"]?.title = "Changed elsewhere \(n)"
                try? FileManager.default.removeItem(at: url)
                try? NexusPackage.write(theirs, to: url)
            }
            m.document.mergeFromDisk()
            passed = seconds
            m.document.mergeFromDisk()
            if closes { m.askToClose() } else { #expect(await !m.mayGo()) }
            for _ in 0..<400 where !m.needsFilePassword { try await Task.sleep(for: .milliseconds(25)) }
            #expect(m.needsFilePassword && scene.document === m && !m.document.documentState.contains(.closed))
            #expect(FilePassword.message(hint: nil, store).contains("export"))
            #expect(try NexusPackage.read(from: url).canvases["c9"] == nil)
            m.needsFilePassword = false
            store.onRead = nil
            m.document.mergeFromDisk()
            #expect(await save(m))
            let saved = try NexusPackage.read(from: url)
            #expect(saved.canvases["c9"] != nil && saved.canvases["c1"]?.title == "Changed elsewhere \(n)")
            await m.document.close()
        }

        /// Two saves overlap: the first is in the file, the second fails. The map then takes in another version of
        /// its file, and the first save's is put back, with its dates: the next save takes that in too, and doesn't go
        /// over it.
        @Test func anEarlierSaveIsntKnownOnceALaterOneFailed() async throws {
            let url = try map("overlap")
            let scene = TouchScene()
            await scene.open(url)?.value
            let m = try #require(scene.document)
            let (document, store) = (m.document, m.document.store)
            store.commitDocument("Edit", focus: "c1") {
                $0.canvases["c9"] = NexusCore.Canvas(id: "c9", title: "Risks", rootText: "Risks")
                $0.canvasOrder.append("c9")
            }
            let number = document.saveCheck.begin(SessionFile.fileCheck(store, at: url, sealed: nil))
            let second = document.saves.begin()
            document.saves.called(second)
            #expect(await save(m))
            for _ in 0..<400 where store.fileBase.isSaving { try await Task.sleep(for: .milliseconds(25)) }
            try #require(!store.fileBase.isSaving)
            document.saveCheck.ended(number)
            document.ended(second, ok: false)

            var theirs = try NexusPackage.read(from: url)
            theirs.canvases["c9"]?.title = "Risks, changed elsewhere"
            let earlier = url.deletingLastPathComponent().appending(path: "earlier-\(UUID().uuidString).nexus")
            try FileManager.default.moveItem(at: url, to: earlier)
            try NexusPackage.write(theirs, to: url)
            document.mergeFromDisk()
            try #require(store.model.canvases["c9"]?.title == "Risks, changed elsewhere")

            try FileManager.default.removeItem(at: url)
            try FileManager.default.moveItem(at: earlier, to: url)
            store.commitDocument("Edit", focus: "c1") { $0.canvases["c1"]?.title = "Edited here" }
            document.updateChangeCount(.done)
            #expect(await save(m))
            let saved = try NexusPackage.read(from: url)
            #expect(saved.canvases["c9"]?.title == "Risks" && saved.canvases["c1"]?.title == "Edited here")
            await document.close()
        }

        /// The held map's file is gone for good: a canvas can still be saved as a document of its own, with the AI
        /// lock, and what's said names that way out.
        @Test func aHeldMapWhoseFileIsGoneCanBeExported() async throws {
            let url = try map("gone")
            let scene = TouchScene()
            await scene.open(url)?.value
            let m = try #require(scene.document)
            let key = PackageCrypto.derive(password: "elsewhere", info: PackageCrypto.newInfo(hint: nil))
            try lockElsewhere(url, key)
            m.document.mergeFromDisk()
            try FileManager.default.removeItem(at: url)
            m.document.mergeFromDisk()
            #expect(m.document.store.saveRefusal?.contains("Save Canvas as Document") == true)
            #expect(await !save(m))
            var saved: DocumentModel?
            m.controller.onSaveDocument = { doc, _ in saved = doc }
            m.run(.saveCanvasAsDocument)
            #expect(saved?.aiLocalOnly == true && saved?.canvases.count == 1)
            await m.document.close()
        }

        /// OPN-514: an open map's file is replaced by one with the AI lock and another password. No request may
        /// leave the iPad and nothing is saved over the file until that password is entered, which is asked for
        /// at once and again at closing. Then the lock is the map's, and what was edited here is saved.
        @Test func aLockWithANewPasswordHoldsTheMap() async throws {
            let url = try map("held")
            let scene = TouchScene()
            await scene.open(url)?.value
            let m = try #require(scene.document)
            let store = m.document.store
            // With that id: `addCanvas` gives a canvas one of the document's own.
            store.commitDocument("Edit", focus: "c1") {
                $0.canvases["c9"] = NexusCore.Canvas(id: "c9", title: "Edited here", rootText: "Edited here")
                $0.canvasOrder.append("c9")
            }
            let key = PackageCrypto.derive(password: "elsewhere", info: PackageCrypto.newInfo(hint: nil))
            try lockElsewhere(url, key)
            let there = NexusPackage.flatten(try FileWrapper(url: url, options: [.immediate]))
            m.document.mergeFromDisk()
            #expect(!store.ai.allowsCloud && !store.setAILocalOnly(false) && store.passwordRefusal != nil)
            await withCheckedContinuation { asked in DispatchQueue.main.async { asked.resume() } }
            #expect(m.needsFilePassword)
            #expect(await !save(m))
            #expect(NexusPackage.flatten(try FileWrapper(url: url, options: [.immediate])) == there)
            m.document.updateChangeCount(.done)
            m.needsFilePassword = false
            m.askToClose()
            #expect(m.needsFilePassword && scene.document === m)
            #expect(!m.unlockFile("wrong", remember: false) && !store.ai.allowsCloud)
            #expect(m.unlockFile("elsewhere", remember: false))
            #expect(store.model.aiLocalOnly && store.saveRefusal == nil && !m.needsFilePassword)
            #expect(store.model.canvases["c9"] != nil)
            #expect(await save(m))
            let files = NexusPackage.flatten(try FileWrapper(url: url, options: [.immediate]))
            let saved = try NexusPackage.read(files: PackageCrypto.decrypt(files, with: key))
            #expect(saved.aiLocalOnly && saved.canvases["c9"] != nil)
            await m.document.close()
        }

        final class Microphone: MapRecording {
            var onUpdate: ((String) -> Void)?
            var onStopped: (() -> Void)?
            var elapsed: TimeInterval { 0 }
            var isListening: Bool { open }
            private(set) var open = false
            func start() async throws { open = true }
            func pause() {}
            func resume() throws {}
            func stop() async -> String {
                open = false
                return "Words"
            }
            func cancel() { open = false }
        }

        /// Ideas for a topic of one canvas aren't there on another, where a tap would add one.
        @Test func ideasDontFollowToAnotherCanvas() async throws {
            let scene = TouchScene()
            await scene.open(try map("ideas"))?.value
            let m = try #require(scene.document)
            let c = m.controller
            c.addCanvas(NexusCore.Canvas(id: "c2", title: "Two", rootText: "Two"))
            c.switchCanvas(to: "c1")
            m.setViewMode(.outline)
            c.useScriptedAI(ScriptedEngine())
            c.requestGhosts()
            #expect(c.ghosts != nil)
            c.switchCanvas(to: "c2")
            #expect(c.ghosts == nil)
            await m.document.close()
        }

        // MARK: OPN-373

        /// Cancel on the sheet that shows a picture being read takes the sheet down.
        @Test func aCancelledImportTakesItsSheetDown() async throws {
            let url = FileManager.default.temporaryDirectory.appending(path: "scan-\(UUID().uuidString).png")
            let picture = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).pngData { c in
                UIColor.white.setFill()
                c.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
            }
            try picture.write(to: url)
            let scene = TouchScene()
            await scene.importFile(url).value
            let progress = try #require(scene.importProgress, "the picture is being read")
            progress.cancel()
            await progress.task?.value
            #expect(scene.importProgress == nil, "the sheet is still up")
            #expect(scene.error == nil && scene.document == nil)
        }

        /// A file still in iCloud when it's asked for, which arrives when the test says so.
        func window(waitingFor url: URL) -> (TouchScene, arrives: () -> Void) {
            let library = TouchLibrary(
                defaults: UserDefaults(suiteName: "windows-\(UUID().uuidString)")!,
                folder: FileManager.default.temporaryDirectory.appending(path: "library-\(UUID().uuidString)"))
            let (arriving, arrived) = AsyncStream<Void>.makeStream()
            library.isPending = { $0 == url }
            library.download = { _ in for await _ in arriving {} }
            return (TouchScene(library: library), { arrived.finish() })
        }

        /// It doesn't replace a map opened while it was on its way; a line says it's here.
        @Test func aFileThatArrivesLateDoesntReplaceTheMap() async throws {
            let (slow, other) = (try map("slow"), try map("other"))
            let (scene, arrives) = window(waitingFor: slow)
            let opening = scene.open(slow)
            await scene.open(other)?.value
            #expect(scene.document?.document.fileURL == other)
            arrives()
            await opening?.value
            #expect(scene.document?.document.fileURL == other, "replaced")
            #expect(scene.heldFiles == [other], "the late file isn't held")
            let name = slow.deletingPathExtension().lastPathComponent
            #expect(scene.document?.controller.toast?.text == "“\(name)” is ready · open it from Home")
            #expect(scene.library.recents.contains { $0.lastPathComponent == slow.lastPathComponent })
            await scene.document?.document.close()
        }

        /// Asked for again after the other one, or with nothing in its way any more, it opens.
        @Test(arguments: [false, true]) func aLateFileStillWantedOpens(_ askedAgain: Bool) async throws {
            let (slow, other) = (try map("slow"), try map("other"))
            let (scene, arrives) = window(waitingFor: slow)
            await scene.open(other)?.value
            let m = try #require(scene.document)
            let opening = scene.open(slow)
            let closed = closing(of: m)
            if askedAgain {
                let third = try map("third")
                await scene.open(third)?.value
                #expect(scene.open(slow) == nil, "it's on its way already")
            } else {
                m.close()
            }
            arrives()
            await opening?.value
            #expect(scene.document?.document.fileURL == slow)
            for await _ in closed {}
            await scene.document?.document.close()
        }

        /// A share link's map that arrives late is saved, as an import's is, and doesn't replace
        /// what's open; with nothing opened meanwhile it's shown with its report.
        @Test(arguments: [false, true]) func aShareLinksMapDoesntReplaceTheMap(_ late: Bool) async throws {
            let other = try map("other")
            let (scene, _) = window(waitingFor: other)
            scene.library.isPending = { _ in false }
            let shared = try Interchange.importFile(name: "Shared.md", data: Data("# Shared\n\n- One\n".utf8))
            let (arriving, arrived) = AsyncStream<Void>.makeStream()
            let opening = scene.openSharedMap {
                for await _ in arriving {}
                return shared
            }
            if late { await scene.open(other)?.value }
            arrived.finish()
            await opening.value
            let saved = try #require(scene.library.recents.first { $0.lastPathComponent.hasPrefix("Shared") })
            if late {
                #expect(scene.document?.document.fileURL == other, "replaced")
                #expect(scene.document?.controller.toast?.text.contains("was imported and saved") == true)
            } else {
                #expect(scene.document?.document.fileURL.lastPathComponent == saved.lastPathComponent)
                #expect(scene.document?.controller.importReport?.source == "Shared.md")
            }
            await scene.document?.document.close()
        }

        /// Merge Documents reads the chosen files off the main actor: each has its row at once.
        @Test func filesToMergeAreReadInTheBackground() async throws {
            let (_, m, _) = try await typing()
            m.controller.openMerge()
            let readings = m.addMergeFiles([XmindHomeTests.fixtures.appending(path: "outline.opml")])
            #expect(m.controller.mergeState?.reading == true, "read before the picker's callback returned")
            for r in readings { await r.value }
            #expect(m.controller.mergeState?.sources.map(\.canvases.count) == [1])
            #expect(m.controller.mergeState?.reading == false)
            m.controller.closeMerge()
            await m.document.close()
        }

        // MARK: D882

        /// The Mac saves a change to the first canvas, which reaches this iPad through the file while
        /// the person types on the second: they stay there, with their text.
        @Test(arguments: [true, false]) func aChangeMadeElsewhereLeavesThePersonThere(_ typing: Bool) async throws {
            var doc = nodeStyleSampleDocument(theme: "classic", style: "soft")
            doc.canvases["c2"] = NexusCore.Canvas(id: "c2", title: "Risks", rootText: "Risks")
            doc.canvasOrder.append("c2")
            let url = FileManager.default.temporaryDirectory.appending(path: "elsewhere-\(UUID().uuidString).nexus")
            try NexusPackage.write(doc, to: url)
            let scene = TouchScene()
            await scene.open(url)?.value
            let m = try #require(scene.document)
            let c = m.controller
            c.switchCanvas(to: "c2")
            if typing {
                c.beginEditing(replacingWith: "")
                c.editorTextDidChange("Risks we kn")
            }
            var other = try NexusPackage.read(from: url)
            other.canvases["c1"]?.title = "Launch plan (Mac)"
            try NexusPackage.write(other, to: url)
            m.document.mergeFromDisk()
            #expect(m.document.store.model.canvases["c1"]?.title == "Launch plan (Mac)", "the change is in")
            #expect(c.canvasID == "c2", "moved")
            if typing {
                #expect(c.mode == .edit && c.edit?.text == "Risks we kn")
                #expect(!m.canvasView.editor.isHidden, "the editor is still up")
            }
            let closed = closing(of: m)
            m.close()
            for await _ in closed {}
            let saved = try NexusPackage.read(from: url).canvases["c2"]
            #expect(saved?.nodes[saved?.root ?? ""]?.text == (typing ? "Risks we kn" : "Risks"))
        }

        /// A document with these chats, open on the iPad.
        func withChats(_ chats: [String]) async throws -> (TouchDocumentModel, URL) {
            var doc = nodeStyleSampleDocument(theme: "classic", style: "soft")
            doc.chats = chats.enumerated().map { i, text in
                var chat = AIChat(id: "chat\(i + 1)", title: text)
                chat.messages = [AIMessage(role: "user", text: text), AIMessage(role: "assistant", text: "Yes.")]
                return chat
            }
            let url = FileManager.default.temporaryDirectory.appending(path: "chats-\(UUID().uuidString).nexus")
            try NexusPackage.write(doc, to: url)
            let scene = TouchScene()
            await scene.open(url)?.value
            let m = try #require(scene.document)
            m.controller.useScriptedAI(ScriptedEngine())
            return (m, url)
        }

        func ask(_ m: TouchDocumentModel, _ question: String) async {
            m.controller.ask(question)
            await m.controller.aiTask?.value
        }

        /// Asking, without an edit to the map, is saved when the document closes (OPN-434).
        @Test func aChatIsSavedWithoutAnEdit() async throws {
            // The app's own settings, which outlast a run: one that was stopped may have left another value.
            let (prefs, key) = (Preferences.shared, "privacy.keepChats")
            let before = prefs.defaults.string(forKey: key)
            prefs.set(key, "document")
            defer { if let before { prefs.set(key, before) } else { prefs.reset(key) } }
            let (m, url) = try await withChats([])
            #expect(!m.document.hasUnsavedChanges)
            await ask(m, "Q?")
            #expect(m.document.hasUnsavedChanges && m.document.undoManager?.canUndo != true)
            let closed = closing(of: m)
            m.close()
            for await _ in closed {}
            let chats = try NexusPackage.read(from: url).chats
            #expect(chats.count == 1 && chats.first?.messages.first?.text == "Q?")
            #expect(chats.first?.messages.count == 2, "and its answer")
        }

        /// A chat that can't be kept on this iPad would be lost with the window (D906): closing asks first, and the
        /// document stays open. Once the chat can be kept, closing keeps it and asks nothing.
        @Test func closingAsksWhenAChatWouldBeLost() async throws {
            // As above: the app's own settings outlast a run.
            let (prefs, key) = (Preferences.shared, "privacy.keepChats")
            let before = prefs.defaults.string(forKey: key)
            prefs.set(key, "mac")
            let (m, url) = try await withChats([])
            let folder = ChatStore.directory
            func setWritable(_ on: Bool) throws {
                try FileManager.default.setAttributes(
                    [.posixPermissions: on ? 0o755 : 0o555], ofItemAtPath: folder.path)
            }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer {
                try? setWritable(true)
                if let before { prefs.set(key, before) } else { prefs.reset(key) }
            }
            try setWritable(false)
            await ask(m, "Q?")
            m.askToClose()
            for _ in 0..<800 where !m.losingChats && !m.document.documentState.contains(.closed) {
                try await Task.sleep(for: .milliseconds(25))
            }
            // Closed already, there's no second closing to wait for.
            try #require(m.losingChats && !m.document.documentState.contains(.closed))
            #expect(try NexusPackage.read(from: url).chats.isEmpty, "never put into the file unasked")
            m.losingChats = false
            try setWritable(true)
            let closed = closing(of: m)
            m.askToClose()
            for await _ in closed {}
            #expect(!m.losingChats)
            guard case .string(let id)? = m.document.store.model.manifestExtra["documentID"] else {
                Issue.record("it has no id")
                return
            }
            #expect(ChatStore.load(documentID: id, seal: .plain).contains { $0.messages.first?.text == "Q?" })
        }

        enum Leaving: CaseIterable {
            case closing, another
            /// Another document is opened while the close button's save is under way.
            case both
        }

        /// The save that comes first as a map with a new chat is closed, or gives way to another, finds the file
        /// with a password that isn't known: the edits are held. The map stays, and asks for that password.
        @Test(arguments: Leaving.allCases) func closingAsksForThePasswordItsSaveFound(_ leaving: Leaving) async throws {
            let chats = try UnkeptChats()
            defer { chats.restore() }
            let url = try map("late")
            let scene = TouchScene()
            await scene.open(url)?.value
            let m = try #require(scene.document)
            m.controller.useScriptedAI(ScriptedEngine())
            await ask(m, "Q?")
            m.document.store.commitDocument("Edit", focus: "c1") { $0.canvases["c1"]?.title = "Edited here" }
            m.document.updateChangeCount(.done)
            let key = PackageCrypto.derive(password: "elsewhere", info: PackageCrypto.newInfo(hint: nil))
            try lockElsewhere(url, key)
            try #require(!m.document.store.isHeld, "nobody has told of it yet")
            if leaving != .another { m.askToClose() }
            if leaving != .closing { #expect(await !m.mayGo()) }
            for _ in 0..<400 where !m.needsFilePassword && !m.losingChats {
                try await Task.sleep(for: .milliseconds(25))
            }
            #expect(m.needsFilePassword && !m.losingChats)
            try #require(scene.document === m && !m.document.documentState.contains(.closed))
            #expect(m.unlockFile("elsewhere", remember: false))
            #expect(await save(m))
            let files = NexusPackage.flatten(try FileWrapper(url: url, options: [.immediate]))
            #expect(try NexusPackage.read(files: PackageCrypto.decrypt(files, with: key)).aiLocalOnly)
            await m.document.close()
        }

        /// Another document opens in the window of one whose chat can't be kept: it asks first, as closing does. Keep
        /// Open leaves the first where it is; Close Anyway shows the other. Once the chat can be kept, the
        /// other opens without a question.
        @Test(arguments: [false, true])
        func anotherDocumentAsksWhenAChatWouldBeLost(_ goes: Bool) async throws {
            let unkept = try UnkeptChats()
            defer { unkept.restore() }
            let (scene, m, first) = try await withUnkeptChat(unkept)
            let second = try sample()
            let opening = scene.open(second)
            try await untilAsked(m, or: opening)
            #expect(scene.document === m)
            answer(m, goes: goes)
            await opening?.value
            #expect(try NexusPackage.read(from: first).chats.isEmpty, "never put into the file unasked")
            if !goes {
                #expect(scene.document === m && !m.document.documentState.contains(.closed))
                #expect(m.controller.toast?.text.contains("is ready") == true, "it says where the other is")
                try unkept.setWritable(true)
                await scene.open(second)?.value
                #expect(!m.losingChats)
                guard case .string(let id)? = m.document.store.model.manifestExtra["documentID"] else {
                    Issue.record("it has no id")
                    return
                }
                #expect(ChatStore.load(documentID: id, seal: .plain).contains { $0.messages.first?.text == "Q?" })
            }
            #expect(scene.document?.document.fileURL.lastPathComponent == second.lastPathComponent)
            await scene.document?.document.close()
        }

        /// A file, or a new map, that waits for the person's answer about the document it replaces is this
        /// window's already: renamed meanwhile and opened in another window, it comes up here, and only here.
        @Test(arguments: [false, true]) func aDocumentWaitingForTheAnswerIsHeld(_ new: Bool) async throws {
            let unkept = try UnkeptChats()
            defer { unkept.restore() }
            let (scene, m, first) = try await withUnkeptChat(unkept)
            let request: Task<Void, Never>?
            if new {
                scene.newDocument(nodeStyleSampleDocument(theme: "classic", style: "soft"), named: "Held")
                request = scene.landing
            } else {
                // With an id, as every file the app has saved: that tells it once it's renamed.
                var model = nodeStyleSampleDocument(theme: "classic", style: "soft")
                model.manifestExtra["documentID"] = .string(UUID().uuidString)
                let url = FileManager.default.temporaryDirectory.appending(path: "held-\(UUID().uuidString).nexus")
                try NexusPackage.write(model, to: url)
                request = scene.open(url)
            }
            try await untilAsked(m, or: request)
            let file = try #require(scene.heldFiles.last { $0 != first })
            let renamed = file.deletingLastPathComponent().appending(path: "renamed-\(UUID().uuidString).nexus")
            try FileManager.default.moveItem(at: file, to: renamed)
            defer { try? FileManager.default.removeItem(at: renamed) }
            let other = TouchScene()
            var reached: TouchDocumentModel?
            let elsewhere = other.open(renamed) { reached = $0 }
            await elsewhere?.value
            #expect(elsewhere == nil && other.document == nil)
            answer(m, goes: true)
            await request?.value
            let shown = try #require(scene.document)
            #expect(shown !== m && reached === shown, "what the other was asked to show, this one shows")
            for w in [scene, other] { await w.document?.document.close() }
        }

        /// Renamed while it waits for the answer, and asked for by its new name in another window, where it has yet
        /// to arrive from iCloud: only once it's read is it known to be the one that waits. What was to be done with
        /// it is done with that one, not with the document that's still on screen there.
        @Test func aLateFileThatWaitsElsewhereGetsItsRequest() async throws {
            let unkept = try UnkeptChats()
            defer { unkept.restore() }
            let (scene, m, _) = try await withUnkeptChat(unkept)
            var model = nodeStyleSampleDocument(theme: "classic", style: "soft")
            model.manifestExtra["documentID"] = .string(UUID().uuidString)
            let folder = FileManager.default.temporaryDirectory
            let file = folder.appending(path: "waits-\(UUID().uuidString).nexus")
            let renamed = folder.appending(path: "renamed-\(UUID().uuidString).nexus")
            try NexusPackage.write(model, to: file)
            defer { try? FileManager.default.removeItem(at: renamed) }
            let request = scene.open(file)
            try await untilAsked(m, or: request)
            let (other, arrives) = window(waitingFor: renamed)
            var reached: [TouchDocumentModel] = []
            let late = try #require(other.open(renamed) { reached.append($0) })
            try FileManager.default.moveItem(at: file, to: renamed)
            arrives()
            await late.value
            #expect(other.document == nil && reached.isEmpty)
            answer(m, goes: true)
            await request?.value
            let shown = try #require(scene.document)
            #expect(shown !== m && reached.count == 1 && reached.first === shown)
            for w in [scene, other] { await w.document?.document.close() }
        }

        /// The person asks for another file while the window waits for their answer: that one comes up, and
        /// the one asked for before it isn't shown on the way.
        @Test func aRequestOvertakenDuringTheQuestionIsntShown() async throws {
            let unkept = try UnkeptChats()
            defer { unkept.restore() }
            let (scene, m, _) = try await withUnkeptChat(unkept)
            var shown: [String] = []
            scene.onDocumentOpened = { shown.append($0.document.fileURL.lastPathComponent) }
            let (before, after) = (try sample(), try sample())
            let first = scene.open(before)
            try await untilAsked(m, or: first)
            let second = scene.open(after)
            // Asked again if the second file is read only after the first answer.
            let answering = Task {
                while !Task.isCancelled {
                    if m.losingChats { answer(m, goes: true) }
                    try? await Task.sleep(for: .milliseconds(20))
                }
            }
            defer { answering.cancel() }
            await first?.value
            await second?.value
            #expect(shown == [after.lastPathComponent])
            #expect(scene.document?.document.fileURL.lastPathComponent == after.lastPathComponent)
            await scene.document?.document.close()
        }

        /// Overtaken like that, and asked for again from another window, with nothing more to do there: it's what the
        /// person wants now, so it comes up. `late`: by a new name, and only once it has arrived from iCloud.
        @Test(arguments: [false, true]) func askedForAgainElsewhereItComesUp(_ late: Bool) async throws {
            let unkept = try UnkeptChats()
            defer { unkept.restore() }
            let (scene, m, _) = try await withUnkeptChat(unkept)
            var shown: [TouchDocumentModel] = []
            scene.onDocumentOpened = { shown.append($0) }
            var model = nodeStyleSampleDocument(theme: "classic", style: "soft")
            let id = JSONValue.string(UUID().uuidString)
            model.manifestExtra["documentID"] = id
            let folder = FileManager.default.temporaryDirectory
            let wanted = folder.appending(path: "wanted-\(UUID().uuidString).nexus")
            let renamed = folder.appending(path: "renamed-\(UUID().uuidString).nexus")
            try NexusPackage.write(model, to: wanted)
            defer { for u in [wanted, renamed] { try? FileManager.default.removeItem(at: u) } }
            let first = scene.open(wanted)
            try await untilAsked(m, or: first)
            let second = scene.open(try sample())
            let (other, arrives) = window(waitingFor: renamed)
            if late {
                let request = try #require(other.open(renamed))
                try FileManager.default.moveItem(at: wanted, to: renamed)
                arrives()
                await request.value
            } else {
                #expect(other.open(wanted) == nil)
            }
            #expect(other.document == nil)
            let answering = Task {
                while !Task.isCancelled {
                    if m.losingChats { answer(m, goes: true) }
                    try? await Task.sleep(for: .milliseconds(20))
                }
            }
            defer { answering.cancel() }
            await first?.value
            await second?.value
            #expect(shown.count == 1 && shown.first === scene.document)
            #expect(scene.document?.controller.store.model.manifestExtra["documentID"] == id, "the other one came up")
            for w in [scene, other] { await w.document?.document.close() }
        }

        /// Asked for from another window, and the person has gone on to other maps in both by the time it arrives from
        /// iCloud by its new name: each window keeps what was asked for last (D784).
        @Test func overtakenElsewhereItStaysAway() async throws {
            let unkept = try UnkeptChats()
            defer { unkept.restore() }
            let (scene, m, _) = try await withUnkeptChat(unkept)
            var model = nodeStyleSampleDocument(theme: "classic", style: "soft")
            model.manifestExtra["documentID"] = JSONValue.string(UUID().uuidString)
            let folder = FileManager.default.temporaryDirectory
            let early = folder.appending(path: "early-\(UUID().uuidString).nexus")
            let renamed = folder.appending(path: "renamed-\(UUID().uuidString).nexus")
            try NexusPackage.write(model, to: early)
            defer { for u in [early, renamed] { try? FileManager.default.removeItem(at: u) } }
            let first = scene.open(early)
            try await untilAsked(m, or: first)
            let (other, arrives) = window(waitingFor: renamed)
            var ran = 0
            let request = try #require(other.open(renamed) { _ in ran += 1 })
            try FileManager.default.moveItem(at: early, to: renamed)
            let (last, there) = (try sample(), try sample())
            await other.open(there)?.value
            let second = scene.open(last)
            arrives()
            await request.value
            let name = renamed.deletingPathExtension().lastPathComponent
            #expect(other.document?.controller.toast?.text == "“\(name)” is already open in another window")
            let answering = Task {
                while !Task.isCancelled {
                    if m.losingChats { answer(m, goes: true) }
                    try? await Task.sleep(for: .milliseconds(20))
                }
            }
            defer { answering.cancel() }
            await first?.value
            await second?.value
            #expect(scene.document?.document.fileURL == last, "the overtaken one came up")
            #expect(other.document?.document.fileURL == there && ran == 0)
            for w in [scene, other] { await w.document?.document.close() }
        }

        /// Quick Capture, from the widgets' link, makes a map of several lines in the window of a document whose
        /// chat can't be kept. Whatever the person answers, the text is in a map: on screen, or in Home.
        @Test(arguments: [false, true]) func aCapturedMapIsKeptWhateverIsAnswered(_ goes: Bool) async throws {
            let unkept = try UnkeptChats(alsoSetting: ["integrations.captureMultiline": "map"])
            defer { unkept.restore() }
            let (scene, m, first) = try await withUnkeptChat(unkept)
            Integrations.shared.attach(scene)
            scene.handle(try #require(URL(string: "opennexus://inbox/add")))
            let capture = try #require(scene.capture)
            let idea = "Hotel \(UUID().uuidString.prefix(6))"
            capture.text = "Trip\n\tFlights\n\t\(idea)"
            capture.save()
            let landing = try #require(scene.landing)
            try await untilAsked(m, or: landing)
            answer(m, goes: goes)
            await landing.value
            capture.onClose()
            #expect(try NexusPackage.read(from: first).chats.isEmpty)
            #expect((scene.document === m) == !goes)
            if !goes { #expect(m.controller.toast?.text.contains("is ready") == true, "it says where it is") }
            let shown = goes ? scene.document?.document.fileURL : scene.library.recents.first
            let made = try #require(shown)
            #expect(made != first)
            let topics = try NexusPackage.read(from: made).orderedCanvases.flatMap { $0.nodes.values.map(\.text) }
            #expect(topics.contains(idea) && topics.contains("Flights"))
            await scene.document?.document.close()
        }

        /// While the document is saved, or the question is up, whoever else asks waits for the same answer: also when
        /// it was the close button that asked.
        @Test(arguments: [false, true], [false, true])
        func aSecondRequestHasTheFirstsAnswer(_ closing: Bool, _ goes: Bool) async throws {
            let unkept = try UnkeptChats()
            defer { unkept.restore() }
            let (_, m, _) = try await withUnkeptChat(unkept)
            if closing { m.askToClose() }
            let requests = (0..<2).map { _ in Task { await m.mayGo() } }
            try await untilAsked(m, or: requests[0])
            answer(m, goes: goes)
            for request in requests { #expect(await request.value == goes) }
            #expect(!m.losingChats && !m.document.documentState.contains(.closed), "whoever asked goes on from here")
            await m.document.close()
        }

        /// Chats are to be kept on this iPad, and can't be: their folder can't be written. The settings are the
        /// app's own and outlast a run, so they're put back.
        @MainActor
        final class UnkeptChats {
            private var before: [String: String?] = [:]
            init(alsoSetting others: [String: String] = [:]) throws {
                try FileManager.default.createDirectory(at: ChatStore.directory, withIntermediateDirectories: true)
                for (key, value) in others.merging(["privacy.keepChats": "mac"], uniquingKeysWith: { $1 }) {
                    before[key] = .some(Preferences.shared.defaults.string(forKey: key))
                    Preferences.shared.set(key, value)
                }
            }

            func setWritable(_ on: Bool) throws {
                try FileManager.default.setAttributes(
                    [.posixPermissions: on ? 0o755 : 0o555], ofItemAtPath: ChatStore.directory.path)
            }

            func restore() {
                try? setWritable(true)
                for (key, value) in before {
                    if let value { Preferences.shared.set(key, value) } else { Preferences.shared.reset(key) }
                }
            }
        }

        func sample() throws -> URL {
            let url = FileManager.default.temporaryDirectory.appending(path: "asks-\(UUID().uuidString).nexus")
            try NexusPackage.write(nodeStyleSampleDocument(theme: "classic", style: "soft"), to: url)
            return url
        }

        /// A window with a document in which something was asked that can't be kept.
        func withUnkeptChat(_ unkept: UnkeptChats) async throws -> (TouchScene, TouchDocumentModel, URL) {
            let url = try sample()
            let scene = TouchScene()
            await scene.open(url)?.value
            let m = try #require(scene.document)
            m.controller.useScriptedAI(ScriptedEngine())
            try unkept.setWritable(false)
            await ask(m, "Q?")
            return (scene, m, url)
        }

        /// Until the document asks, or `request` has ended without that, which fails the test.
        func untilAsked<T: Sendable>(_ m: TouchDocumentModel, or request: Task<T, Never>?) async throws {
            let (settled, settle) = AsyncStream<Void>.makeStream()
            if !m.losingChats {
                withObservationTracking {
                    _ = m.losingChats
                } onChange: {
                    settle.finish()
                }
                Task {
                    _ = await request?.value
                    settle.finish()
                }
                for await _ in settled {}
            }
            try #require(m.losingChats)
        }

        /// As the alert does it.
        func answer(_ m: TouchDocumentModel, goes: Bool) {
            m.losingChats = false
            m.answerLosing(goes: goes)
        }

        /// A topic that goes and comes back while a word is half typed: the iPad's editor opens again
        /// with the caret where it was.
        @Test func theEditorReopensWithTheCaretWhereItWas() async throws {
            let (_, m, _) = try await typing()
            let (c, editor) = (m.controller, m.canvasView.editor)
            let id = try #require(c.canvas.nodes.first { $0.value.text == "Pricing" }?.key)
            c.commitEdit()
            c.select(id)
            c.beginEditing(replacingWith: "")
            editor.insertText("Hello wold")
            editor.selectedRange = NSRange(location: 8, length: 0)
            let store = m.document.store
            let with = store.model
            var without = with
            var e = CanvasEditor(c.canvas)
            try e.delete([id])
            without.canvases[c.canvasID] = e.canvas
            store.change {
                store.applyRemote(with.canvasSetPatch(to: without, focus: c.canvasID, actionName: ""))
                store.applyRemote(without.canvasSetPatch(to: with, focus: c.canvasID, actionName: ""))
            }
            #expect(c.mode == .edit && !editor.isHidden)
            editor.insertText("r")
            #expect(c.edit?.text == "Hello world")
            await m.document.close()
        }

        /// A card still showing when the window goes, or the app leaves the screen: its text is in the
        /// file, as a topic.
        @Test(arguments: [false, true]) func aCardStillShowingIsSaved(_ inTheBackground: Bool) async throws {
            let (scene, m, url) = try await typing()
            let c = m.controller
            let id = try #require(c.canvas.nodes.first { $0.value.text == "Pricing" }?.key)
            c.commitEdit()
            c.beginEditing(id)
            c.editorTextDidChange("Pricing in detail")
            var e = CanvasEditor(c.canvas)
            try e.delete([id])
            m.document.store.applyRemote(e.patch(actionName: ""))
            #expect(c.keptTexts == ["Pricing in detail"])
            if inTheBackground {
                await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                    scene.enteredBackground { done.resume() }
                }
            } else {
                let closed = closing(of: m)
                TouchScene.windows.windowGone(scene)
                for await _ in closed {}
            }
            let saved = try #require(try NexusPackage.read(from: url).orderedCanvases.first)
            #expect(saved.nodes.values.contains { $0.text == "Pricing in detail" })
            if inTheBackground { await m.document.close() }
        }
    }
}
