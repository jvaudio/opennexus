import CoreGraphics
import Foundation
import NexusAI
import NexusCore
import NexusFormat
import NexusInterchange
import NexusKeys
import NexusLayout
import NexusScene
import NexusTheme
import Observation
import os

/// The canvas's three always-visible states (brief §4). Esc always leads back to Select.
public enum CanvasMode: String, Sendable {
    case select, edit, connect
}

/// A node's text editor session.
public struct EditSession: Equatable, Sendable {
    /// The topic being edited (for element labels: the element's anchor topic).
    public var node: NodeID
    public var text: String
    /// Rich-text runs while editing.
    public var marks: [TextMark] = []
    /// Set when editing a relationship label, boundary title or zone title.
    public var element: ElementRef?
    /// Select all text when the editor opens (new topics, so typing replaces the default).
    public var selectAll: Bool
    /// Text to insert on open (typing over a selection starts with this character).
    public var pendingInput: String?
    /// Something was typed since the editor opened.
    public var typed = false
    /// Where the caret goes, or what's selected, when the editor opens on text it had before.
    public var caret: NSRange?
    /// After this session commits, edit this topic (a decision branch: label, then step).
    public var then: NodeID?
}

public struct Toast: Equatable, Sendable {
    /// Who says it: AI's wait while Present is on (`sayAI`).
    enum Source: Sendable {
        case app, ai
        /// How far an AI request is: nothing to say later.
        case aiProgress
    }

    public var text: String
    public var serial: Int
    var source = Source.app
}

let signposter = OSSignposter(subsystem: "com.opennexus.canvas", category: .pointsOfInterest)

/// The canvas's brain: modes, selection, editing and every keyboard command, with no
/// view code, so the whole keyboard flow is testable headless.
@MainActor
@Observable
public final class CanvasController {
    public let store: DocumentStore
    public private(set) var canvasID: CanvasID {
        didSet {
            guard canvasID != oldValue else { return }
            presenceDidChange()
            // Ideas are for a topic of the canvas they were asked on, and every canvas has its own n1.
            dropIdeas()
            aiAnswerSeen()
            // The consent sheet asks for that canvas too; once the switch is done, it goes.
            if aiConsent != nil { Task { @MainActor [weak self] in self?.dropStaleConsent() } }
        }
    }
    public internal(set) var mode: CanvasMode = .select
    public internal(set) var selection: Selection {
        didSet {
            scheduleGuideUpdate()
            if selection != oldValue { presenceDidChange() }
        }
    }
    /// A selected non-topic element (relationship, boundary, summary, callout, zone).
    public internal(set) var selectedElement: ElementRef? {
        didSet { scheduleGuideUpdate() }
    }
    /// The zones selected together with the selected zone (⇧- or ⌘-click, Select All
    /// Zones; D228). Only meaningful while it holds the selected element: see
    /// `selectedZones`.
    var zoneGroup: [String] = []
    /// Connect mode state (⇧⌘L).
    public internal(set) var connect: ConnectState?
    public internal(set) var edit: EditSession? {
        didSet {
            if edit?.node != oldValue?.node {
                editorSelection = nil
                editingDidChange()
            }
            // A highlighted suggestion is the edit's own: one left by an edit that ended
            // (Esc) would be picked by a later edit's ↩ (review of #71).
            if edit == nil || oldValue == nil || edit?.node != oldValue?.node || edit?.element != oldValue?.element {
                suggestionIndex = nil
            }
        }
    }
    /// What's selected in the open editor, or where its caret is: the editor says so as it moves.
    @ObservationIgnored public var editorSelection: NSRange?
    /// The slash menu (`/`), in Select mode or at the start of an empty topic.
    public internal(set) var slash: SlashState?
    /// The Convert picker (⌥⌘T).
    public internal(set) var convert: ConvertState?
    /// Panels on technical canvases.
    public var iconLibraryVisible = false
    public var threatTableVisible = false
    /// The DFD violation whose card is showing.
    public internal(set) var focusedViolation: String?
    // MARK: On-device AI (M6)
    /// The model behind every AI feature: the document's one provider router (OPN-120,
    /// OPN-315), shared by every controller of the document (`DocumentStore.ai`), which uses
    /// Apple's on-device model until a provider is chosen. Only the package sets another (the
    /// tour, tests): app code can't put an engine that never saw the document's lock behind a
    /// controller (review of PR 41, F4); `useScriptedAI` is its one way to a stand-in.
    @ObservationIgnored public package(set) var ai: any AIEngine {
        didSet { aiAvailability = ai.availability }
    }
    public internal(set) var aiAvailability: AIAvailability = .ready
    /// Ghost suggestions under a topic (⌥Space).
    public package(set) var ghosts: GhostState?
    /// The prompt bar (⇧⌘Space), anchored to a topic.
    public internal(set) var promptBar: PromptBarState?
    /// The AI panel and the guide share the trailing slot: opening one closes the other.
    public var aiPanelVisible = false {
        didSet {
            if aiPanelVisible { guideVisible = false }
            aiAnswerSeen()
        }
    }
    /// Guide mode's panel (⌃⌘G, M41). Window state: never stored.
    public var guideVisible = false {
        didSet {
            guard guideVisible != oldValue else { return }
            if guideVisible { aiPanelVisible = false }
            updateGuide()
        }
    }
    /// The guide's progress, recomputed the run-loop turn after an edit or a selection change.
    public internal(set) var guideProgress: GuideProgress?
    @ObservationIgnored var guideUpdatePending = false
    /// The last evaluation and what it was of (revision, canvas, guide, skips): selection
    /// changes reuse it.
    @ObservationIgnored var guideCache: (key: String, progress: GuideProgress)?
    /// Shows the Format panel (the window owns it); Set Node Type… uses it.
    @ObservationIgnored public var onShowFormatPanel: (() -> Void)?
    public internal(set) var activeChat: String?
    /// The chats an answer is still arriving in (OPN-410).
    @ObservationIgnored var answers: [ArrivingAnswer] = []
    public internal(set) var aiBusy: String?
    /// An answer streaming into the panel.
    public internal(set) var aiStreaming: String?
    /// A plan previewed on the canvas (drawn as ghosts).
    public internal(set) var previewPlan: ChangePlan?
    /// "Apple Intelligence is off…": shown in place when an entry point can't run.
    public internal(set) var aiNotice: String?
    /// An answer that came while its chat was out of sight, until the person sees it or puts the word of
    /// it away. It says nothing of what the answer is.
    public internal(set) var aiAnswerWaits: AIAnswerWaiting?
    /// The consent sheet: the provider an AI request is waiting to be sent to (OPN-171).
    public internal(set) var aiConsent: AIConsentAsk?
    /// The request waiting for it. In memory only, and gone with the sheet.
    @ObservationIgnored var aiHeld: AIHeldRequest?
    /// Where this window can show the sheet (`AIConsentHost`).
    @ObservationIgnored var consentHosts: [WeakConsentHost] = []
    /// A place for the sheet came, went or shows it now (tests wait for it).
    @ObservationIgnored var onConsentPlace: (() -> Void)?
    /// Where the request the panel is waiting for goes.
    var aiGoing: AIDestination?
    /// Time from ⌥Space to the first ghost, for the performance budget.
    public internal(set) var lastGhostLatency: TimeInterval?
    @ObservationIgnored var aiTask: Task<Void, Never>?
    @ObservationIgnored var idleSuggestion: Task<Void, Never>?
    /// Export scope: only these topics are drawn (offscreen exporters set it).
    @ObservationIgnored public var isolate: Set<NodeID>?
    /// Zone-scoped exports: this zone is drawn with what `isolate` keeps.
    @ObservationIgnored public var isolateZone: String?
    /// An AI+ sheet (translate, mask, sticker, record, remove background).
    public internal(set) var aiSheet: AISheet? {
        // Nothing listens without its sheet, however that went.
        didSet {
            if oldValue == .record, aiSheet != .record { cancelRecording() }
            if aiSheet != oldValue { aiSheetDraft = AISheetDraft() }
        }
    }
    /// What the person has done in it. Here and not in its view, which goes while Present is on.
    private(set) var aiSheetDraft = AISheetDraft()
    /// Record to Map, while it listens. Here and not in its sheet, so that the document's lock can stop it.
    public internal(set) var recording: RecordingSession?
    /// Why the last recording couldn't start.
    public internal(set) var recordingError: String?
    /// The document was locked during a recording, until the person has read so.
    public internal(set) var recordingStopped = false
    /// The microphone stopped by itself during a recording, until the person has read so.
    public internal(set) var recordingCutOff = false
    /// Ends a recording whose microphone stopped by itself.
    @ObservationIgnored var recordingEnding: Task<Void, Never>?
    /// The system's models behind the AI sheets and Image to Map.
    @ObservationIgnored var mediaAI = MediaAI()
    /// How often the document was sealed: what was asked for before doesn't arrive after.
    @ObservationIgnored private(set) var aiSeals = 0
    /// What AI had to say while Present was on: the last of it.
    @ObservationIgnored private var aiToastWaits: String?
    /// What AI made while Present was on, to put into the document at the end.
    @ObservationIgnored private var aiLandings: [AILanding] = []
    /// What a recording's transcript waited for came too late: the document was locked first. Said once
    /// it's unlocked, until the person has read so.
    public internal(set) var recordingDropped = false
    /// An audio note while it's recorded. Here and not in its popover, so that the document's lock can
    /// stop it.
    var audioNote: AudioNoteRecording?
    /// The system's recorder of audio notes, and where it writes them; tests have their own.
    @ObservationIgnored var noteRecorder: @MainActor (URL) -> (any NoteRecorder)? = { SystemNoteRecorder($0) }
    @ObservationIgnored public internal(set) var privateFiles = PrivateFiles.shared
    /// A revision of the document being fetched to be put in its place.
    @ObservationIgnored var restoring: Task<Void, Never>?
    // Files, import and export (M7).
    public internal(set) var exportState: ExportState?
    public internal(set) var mapShot: MapShotState? {
        didSet { if oldValue != mapShot { onSceneChange?(true) } }
    }
    public internal(set) var printState: PrintLayout.Options?
    public internal(set) var mergeState: MergeState?
    /// Pictures the merge sheet is reading, by name (D191).
    @ObservationIgnored var mergeReads: [String: Task<Void, Never>] = [:]
    public internal(set) var importReport: ImportReport?
    /// Texts whose topic or canvas was removed while they were being typed (OPN-382), until the
    /// person closes the card that shows them.
    public internal(set) var keptTexts: [String] = []
    /// The same while the document is locked: in memory only, and shown again once it's unlocked.
    @ObservationIgnored var hiddenTexts: [String] = []
    /// The texts on the card were typed into an encrypted document: they go into no other kind.
    @ObservationIgnored var textsAreSecret = false
    /// Counts what's typed, in a topic or a popover, so the idle lock knows that someone is here.
    @ObservationIgnored public internal(set) var typedCount = 0
    /// The document locked: the host closes the popovers that show its content.
    @ObservationIgnored public var onLocked: (() -> Void)?
    /// What's typed in the note's or the legend's popover and not yet in the document.
    @ObservationIgnored var popoverDraft: PopoverDraft?
    /// File › Share Link… (M44): the sheet, why it can't open, and Manage Share Links….
    public internal(set) var shareState: ShareState?
    public var shareNotice: ShareCenter.Failure?
    public var manageLinks = false
    @ObservationIgnored public var shareCenter: ShareCenter = .shared
    /// The document's file, for links that update when it's saved (the app sets it).
    @ObservationIgnored public var documentPath: String?
    @ObservationIgnored var shareRepublish: Task<Void, Never>?
    /// Sync (M45): Resolve Conflicts (and what waits after it), Sync History…, and
    /// conflict copies other apps' sync left beside the document.
    public internal(set) var resolveState: ResolveState?
    @ObservationIgnored var resolveQueue: [ResolveState] = []
    public internal(set) var syncHistory: SyncHistoryState?
    public internal(set) var conflictCopies: [ConflictCopy] = []
    @ObservationIgnored public var syncCenter: SyncCenter = .shared
    /// Live co-editing (M46): File › Collaborate… and Join Session…, why they can't open,
    /// and whose view this person follows.
    public internal(set) var collabSheet: CollabSheetState?
    public internal(set) var joinSheet: JoinSheetState?
    public var collabNotice: CollabCenter.Failure?
    public internal(set) var following: String?
    /// Bumped when someone's presence changes (the toolbar's avatars follow it).
    public internal(set) var presenceSerial = 0
    @ObservationIgnored public var collabCenter: CollabCenter = .shared
    /// The document's id, which sessions are kept by (the app sets it).
    @ObservationIgnored public var documentIDProvider: (() -> String)?
    /// The app opens a session's copy from an invite link.
    @ObservationIgnored public var onJoinSession: ((String) -> Void)?
    /// The app's part of a session starting (undo history) and ending.
    @ObservationIgnored public var onCollabAttached: ((CollabSession) -> Void)?
    @ObservationIgnored public var onCollabEnded: (() -> Void)?
    /// The canvas redraws other people's marks; VoiceOver hears announcements.
    @ObservationIgnored public var onPresence: (() -> Void)?
    @ObservationIgnored public var onAnnounce: ((String) -> Void)?
    /// The part of the canvas in view, in canvas coordinates (the view keeps it current).
    @ObservationIgnored public var viewport: CGRect? {
        didSet { if viewport != oldValue { presenceDidChange() } }
    }
    @ObservationIgnored var announcedEditors: [String] = []
    /// Reads a conflict copy (tests replace it).
    @ObservationIgnored public var readCopy: (ConflictCopy) throws -> DocumentModel = ConflictCopies.read
    /// Merged copies are done with: the app resolves iCloud's versions and trashes the files.
    @ObservationIgnored public var onConflictCopiesMerged: (([ConflictCopy]) -> Void)?
    /// File › Set Password… sheet (the app encrypts on save).
    public var passwordSheet = false
    public var documentEncrypted = false
    @ObservationIgnored public var onSetPassword: ((String, String?, Bool) -> Void)?
    @ObservationIgnored public var onRemovePassword: (() -> Void)?
    /// File › Revert To › Browse Recovery Snapshots…
    public var snapshots: [RecoverySnapshot]?
    @ObservationIgnored public var onRestoreSnapshot: ((RecoverySnapshot) -> Void)?
    /// Merge sheet › + Add… (the app shows an open panel, then calls `addMergeSource`).
    @ObservationIgnored public var onChooseMergeFiles: (() -> Void)?
    /// The first-run tour, while it runs (M8).
    public var tour: TourController?
    @ObservationIgnored public var onTourEnded: ((TourController) -> Void)?
    /// The third time a command is run with the mouse, this suggests its key (M8 tips).
    @ObservationIgnored var mouseUses: [CommandID: Int] = [:]
    public var tip: Tip?
    /// ZEN's "Today" focus timer (Settings › Appearance › ZEN & chrome).
    @ObservationIgnored var zenStarted: Date?
    /// Forces the system appearance for "Follow system light / dark" (tests).
    @ObservationIgnored public var systemIsDark: Bool?
    /// The canvas's counts, cached per document revision: the status bar re-renders on
    /// every zoom step, and counting 5,000 topics each time cost a frame (M10).
    public var canvasCounts: CanvasCounts {
        let key = (store.revision, canvasID)
        if let c = countsCache, c.0 == key.0, c.1 == key.1 { return c.2 }
        let counts = CanvasCounts(canvas)
        countsCache = (key.0, key.1, counts)
        return counts
    }
    @ObservationIgnored private var countsCache: (Int, CanvasID, CanvasCounts)?

    /// Bumped on every scene rebuild (caches keyed on the scene, like the minimap's).
    @ObservationIgnored public private(set) var sceneRevision = 0
    /// Offscreen exports and previews draw the canvas's own theme, whatever the
    /// appearance of the Mac that made them (D119).
    @ObservationIgnored public var rendersThemeAsNamed = false
    /// Set by the first key press; the empty-canvas hints fade then.
    public internal(set) var hasPressedKey = false
    /// What the controller asks of the platform: the pasteboard, appearance, names and
    /// VoiceOver (M47a).
    @ObservationIgnored public var host: any CanvasHost = CanvasHosts.platform()
    /// The clipboard (tests use a memory one).
    public var pasteboard: any CanvasPasteboard {
        get { host.pasteboard }
        set { host.pasteboard = newValue }
    }
    /// The app's save panel: data and a suggested file name.
    @ObservationIgnored public var onSaveFile: ((Data, String) -> Void)?
    /// Choose a folder, then write these files (split by branch).
    @ObservationIgnored public var onSaveFolder: (([(String, Data)]) -> Void)?
    /// Map Shot: saved to the folder from Settings › Export.
    @ObservationIgnored public var onSaveMapShot: ((Data, String) -> Void)?
    @ObservationIgnored public var onPrintPDF: ((Data, String) -> Void)?
    @ObservationIgnored public var onSaveDocument: ((DocumentModel, String) -> Void)?
    /// "Use a local model" and ⌘, open Settings › AI.
    @ObservationIgnored public var onOpenAISettings: (() -> Void)?
    /// Opens Settings at a pane ("privacy", "sharing").
    @ObservationIgnored public var onOpenSettings: ((String) -> Void)?
    /// Opens Settings › Shortcuts, recording a new key for the command (the palette's
    /// "Shortcuts › …" row).
    @ObservationIgnored public var onRebind: ((CommandID) -> Void)?
    /// Give keyboard focus back to the canvas (after the prompt bar or a panel field).
    @ObservationIgnored public var onRestoreFocus: (() -> Void)?

    // MARK: Task planning (M11)
    /// The Task editor (⌃⌘T), while it's open.
    public internal(set) var taskEditor: TaskEditorState?
    /// Gantt rows the user collapsed (view state, D146).
    public internal(set) var ganttCollapsed: Set<NodeID> = []
    public internal(set) var ganttScale: GanttScale = .day
    /// The Gantt view has keyboard focus (its key scope is active).
    @ObservationIgnored public var ganttFocused = false
    /// Scroll the Gantt so this day shows (Go to Today).
    @ObservationIgnored public var onGanttScroll: ((TaskDate) -> Void)?
    /// "Today" for task lines and the Gantt (tests pin it).
    @ObservationIgnored public var today: TaskDate?
    /// The legend has the keyboard: arrows move it (M21, D203).
    public internal(set) var legendSelected = false

    // MARK: Views & navigation (M5)
    /// Canvas, Outline, Split or Gantt (⌘1–4).
    public var viewMode: CanvasViewMode = .canvas {
        didSet {
            guard viewMode != oldValue else { return }
            onViewMode?(viewMode)
            aiAnswerSeen()
            // The view that came up took the focus from the consent sheet over it.
            consentShowing?.takeFocus()
        }
    }
    public internal(set) var palette: PaletteState?
    public internal(set) var jump: JumpState?
    /// Focus (⌘.): the branch shown as the whole map.
    public internal(set) var focusRoot: NodeID?
    public var filterBarVisible = false
    public internal(set) var filterClauses: [NodeFilter.Clause] = []
    public internal(set) var filterHides = false
    /// The navigation panel tab (1 Search … 5 To-dos), nil when hidden.
    public var navTab: Int? {
        didSet { if let navTab { lastNavTab = navTab } }
    }
    /// The navigation tab last open, however it was opened: what the toolbar's navigator
    /// button reopens. Outline until one is chosen.
    public private(set) var lastNavTab = 2
    public internal(set) var search = SearchState()
    /// Bumped to move keyboard focus into the search field (⌘F).
    public internal(set) var searchFocusSerial = 0
    /// Markers and labels highlighted from the Tags tab (`marker:…`, `label:…`).
    public internal(set) var tagHighlight: Set<String> = []
    public internal(set) var zen = false
    public internal(set) var present: PresentState? {
        didSet { if (present == nil) != (oldValue == nil) { presentBeganOrEnded() } }
    }
    public var countsVisible = false
    /// The camera zoom, for the zoom control.
    public package(set) var zoom: Double = 1
    @ObservationIgnored public var onViewMode: ((CanvasViewMode) -> Void)?
    /// The outline pane has keyboard focus (its key scope is active).
    @ObservationIgnored public var outlineFocused = false
    @ObservationIgnored public var onOutlineEditChange: ((EditSession?) -> Void)?
    @ObservationIgnored public var onZen: ((Bool) -> Void)?
    @ObservationIgnored public var onPresent: ((Bool) -> Void)?
    /// Export the deck: "PDF", "PowerPoint", "Keynote" or "Video".
    @ObservationIgnored public var onExportSlides: ((String) -> Void)?
    /// P while presenting: show or hide the presenter view.
    @ObservationIgnored public var onTogglePresenter: (() -> Void)?
    /// Frames a set of topics (focus, jump, present); `stage` is the slide's aspect, if any.
    @ObservationIgnored public var onFrame: (([NodeID], Double?) -> Void)?
    /// Commands the window runs (new canvas, format panel, export …), for the palette.
    @ObservationIgnored public var externalCommands: Set<CommandID> = []
    @ObservationIgnored public var onExternalCommand: ((CommandID) -> Void)?

    /// The highlighted protocol suggestion while an architecture label is edited.
    public internal(set) var suggestionIndex: Int?
    /// True while a suggestion picked with ↩ commits: its text is meant, even unchanged.
    @ObservationIgnored var suggestionPicked = false
    /// Bumped when a conversion starts, so the view uses the 600 ms morph.
    public internal(set) var morphSerial = 0
    /// Adds a canvas to the document (the window wires this to an undoable insert).
    /// Saves text the user exported (CSV): suggested name and contents.
    @ObservationIgnored public var onSaveText: ((String, String) -> Void)?
    /// Replaces the live editor's text (slash menu picks clear their `/query`).
    @ObservationIgnored public var onEditorReplaceText: ((String) -> Void)?
    /// Puts the editor's caret at a UTF-16 offset (`/chem`, M48).
    @ObservationIgnored public var onEditorCaret: ((Int) -> Void)?
    public private(set) var toast: Toast?
    public var cheatSheetVisible = false
    public private(set) var scene = Scene()

    @ObservationIgnored public internal(set) var registry: CommandRegistry
    @ObservationIgnored let baseRegistry: CommandRegistry
    /// App preferences (Settings). Tests inject an isolated store.
    @ObservationIgnored public var prefs: Preferences = .shared {
        didSet { observePreferences() }
    }
    @ObservationIgnored var prefsObserver: (any NSObjectProtocol)?
    /// Formulas typeset in the background redraw the canvas (M48).
    @ObservationIgnored var mathObserver: (any NSObjectProtocol)?
    /// Bumps when preferences change (overlays read it).
    public internal(set) var prefsRevision = 0
    @ObservationIgnored public var profile: KeyProfile = .openNexus {
        didSet { rebuildLookup() }
    }
    @ObservationIgnored public var customBindings: [CommandID: [KeyChord]] = [:] {
        didSet { rebuildLookup() }
    }
    @ObservationIgnored private var lookup: [Scope: [KeyChord: CommandID]] = [:]
    @ObservationIgnored let builder: SceneBuilder
    @ObservationIgnored private var toastSerial = 0
    @ObservationIgnored private var committingOwnPatch = false
    /// ⌥⌘C / ⌥⌘V style clipboard.
    @ObservationIgnored var styleClipboard: (style: TopicStyle, quick: String?)?
    /// Asks the view to morph node looks on the next update (node style changes).
    @ObservationIgnored public var onMorph: (() -> Void)?
    /// Asks the host to present a popover or sheet (note, link, labels, markers…).
    @ObservationIgnored public var onRequest: ((CanvasRequest) -> Void)?
    /// Opens a web or file URL (the app routes it to NSWorkspace).
    @ObservationIgnored public var onOpenURL: ((URL) -> Void)?
    /// Topic-link history for ⌘[ (fly back).
    @ObservationIgnored var linkHistory: [(CanvasID, NodeID)] = []

    /// Called after the scene changes. `animated` is false for edits that must not move
    /// anything (typing into the edited node still reflows, but without delay).
    @ObservationIgnored public var onSceneChange: ((_ animated: Bool) -> Void)?
    /// Asks the view to bring a node into view.
    @ObservationIgnored public var onReveal: ((NodeID) -> Void)?
    /// Asks the view to start or stop the text editor.
    @ObservationIgnored public var onEditChange: ((EditSession?) -> Void)?
    /// View-level commands (zoom, fit) the view handles itself.
    @ObservationIgnored public var viewCommandHandler: ((CommandID) -> Bool)?
    @ObservationIgnored public var viewCommandValidator: ((CommandID) -> Bool)?
    /// Where a new floating topic goes when created from the keyboard.
    @ObservationIgnored public var floatingPlacement: (() -> CGPoint)?
    /// Where the empty-canvas menu's Add Floating Topic puts the topic (M17).
    @ObservationIgnored var menuFloatingPoint: CGPoint?

    public init(
        store: DocumentStore, canvasID: CanvasID? = nil, registry: CommandRegistry = .standard,
        measurer: NodeMeasurer = NodeMeasurer()
    ) {
        self.store = store
        self.ai = store.ai.router
        let id = canvasID ?? store.model.canvasOrder.first ?? "c1"
        self.canvasID = id
        self.registry = registry
        self.baseRegistry = registry
        self.builder = SceneBuilder(measurer: measurer)
        self.selection = Selection(store.model.canvases[id]?.root ?? "n1")
        rebuildLookup()
        rebuildScene()
        store.addObserver(self) { [weak self] patch in self?.storeDidApply(patch) }
        // An edit turned away because the document is read-only (OPN-297): the notice says
        // why; the toast, in the window whose edit it was, says it happened. A locked one has no notice, so
        // the toast says why.
        store.observeReadOnly(self) { [weak self] why in
            guard let self else { return }
            self.showToast(self.store.isLocked ? why : Loc.t("Read only: your changes aren’t kept"))
        }
        store.follow(self)
        observePreferences()
    }

    // MARK: Model access

    public var canvas: Canvas {
        store.canvas(canvasID) ?? Canvas(id: canvasID, title: "")
    }

    /// Custom themes, colour themes and quick styles saved in the document (`theme.json`).
    public var library: StyleLibrary { StyleLibrary(json: store.model.theme) }

    public var theme: Theme { Theme.named(canvas.style.theme, custom: library.themes) }

    public var styleEnvironment: StyleEnvironment {
        let lib = library
        var theme = Theme.named(canvas.style.theme, custom: lib.themes)
        // Present mode's slide theme swaps to the theme's dark or light counterpart.
        if present != nil {
            switch canvas.presentation.theme {
            case "dark" where !theme.isDark: theme = Theme.named(theme.counterpart ?? "graphite", custom: lib.themes)
            case "light" where theme.isDark: theme = Theme.named(theme.counterpart ?? "classic", custom: lib.themes)
            default: break
            }
        }
        theme = contrastTheme(zenTheme(followSystemTheme(theme)))
        var env = StyleEnvironment(
            theme: theme, canvasStyle: canvas.style,
            customPalettes: lib.palettes, customQuickStyles: lib.quickStyles)
        env.adaptText = prefs.bool("appearance.adaptText")
        return env
    }

    public func switchCanvas(to id: CanvasID) {
        guard store.canvas(id) != nil, id != canvasID else { return }
        if mode == .edit { commitEdit() }
        canvasID = id
        selection = Selection(canvas.root)
        mode = .select
        rebuildScene()
        onSceneChange?(false)
        onReveal?(selection.primary)
    }

    /// Commits an edit as this window's (`DocumentStore.acting(as:)`): turned away because the
    /// document is read-only, it's this window that says so.
    /// Returns whether it applied.
    /// One that would turn a canvas of an editable document into a type that didn't load
    /// (Structure › Mind Map when the mind map's package failed) is turned away too (OPN-297).
    @discardableResult
    func commitOwn(_ patch: Patch) -> Bool {
        if store.readOnlyMessage == nil, Self.bringsUnloadedType(patch) {
            showToast(Self.bringsUnloadedTypeRefusal)
            return false
        }
        return store.acting(as: self) { store.commit(patch) }
    }

    /// Whether `patch` leaves a canvas whose type didn't load. In an editable document no
    /// canvas has one, so any is one the patch brings.
    static func bringsUnloadedType(_ patch: Patch) -> Bool {
        var types = patch.canvases.values.compactMap { $0.after?.type }
        if let t = patch.metaAfter?.type { types.append(t) }
        return types.contains { DiagramKit.failure($0) != nil }
    }

    static var bringsUnloadedTypeRefusal: String {
        Loc.t("That would bring a diagram type that didn’t load · nothing changes")
    }

    /// A document-level edit as this window's (`DocumentStore.commitDocument`): the edit, or
    /// nil when it was turned away, so the caller neither switches canvas nor reports success.
    /// One that would bring a canvas whose type didn't load into an editable document (Merge,
    /// Paste Canvas, a Map of Content when the mind map's package failed) is turned away too
    /// (OPN-297): the document would be read-only, never saved, and with no step to undo.
    /// Changes from disk don't come through here, and still apply.
    @discardableResult
    func commitDocument(_ actionName: String, focus: CanvasID, _ body: (inout DocumentModel) -> Void) -> Patch? {
        let editable = store.readOnlyMessage == nil
        var brought = false
        let patch = store.acting(as: self) {
            store.commitDocument(actionName, focus: focus) { d in
                let before = d
                body(&d)
                if editable, !DiagramKit.unloadedTypes(in: d).isEmpty {
                    brought = true
                    d = before
                }
            }
        }
        guard !brought else {
            showToast(Self.bringsUnloadedTypeRefusal)
            return nil
        }
        return patch
    }

    /// Runs an edit against the current canvas and commits it as one undo step.
    @discardableResult
    func perform<T>(
        _ actionName: String, refresh: Bool = true, selectionAfter: ((T) -> Selection)? = nil,
        _ body: (inout CanvasEditor) throws -> T
    ) -> T? {
        var editor = CanvasEditor(canvas)
        do {
            let result = try body(&editor)
            let after = selectionAfter?(result) ?? selection
            let patch = editor.patch(actionName: actionName, selectionBefore: selection, selectionAfter: after)
            let before = selection
            selection = after
            if !patch.isEmpty {
                committingOwnPatch = true
                let applied = commitOwn(patch)
                committingOwnPatch = false
                // Turned away (read-only, view only): the caller mustn't go on as if it applied,
                // editing or selecting a topic that isn't there. The canvas is drawn again from
                // the document, not from what was typed or dragged before the edit was turned away.
                guard applied else {
                    selection = before
                    if refresh {
                        rebuildScene()
                        onSceneChange?(true)
                    }
                    return nil
                }
            }
            if refresh {
                rebuildScene()
                onSceneChange?(true)
            }
            return result
        } catch let refusal as TreeOperationRefusal {
            showToast(refusal.description)
        } catch {
            showToast(String(describing: error))
        }
        return nil
    }

    /// The document was sealed by its password: nothing AI made from what it held stays on the screen
    /// or still comes, nor a question that waits (D730). Toasts and the notice go too, whatever they
    /// say: an error can repeat what was asked. A recording is stopped and dropped, and that is said.
    private func dropAIContent() {
        aiSeals += 1
        if recording != nil {
            cancelRecording()
            recordingStopped = true
        }
        if audioNote != nil {
            cancelAudioNote()
            recordingStopped = true
        }
        if aiLandings.contains(where: \.isTranscript) { recordingDropped = true }
        recordingCutOff = false
        recordingError = nil
        aiToastWaits = nil
        aiLandings = []
        dropHeldAI()
        aiTask?.cancel()
        aiTask = nil
        dropIdeas()
        aiBusy = nil
        aiStreaming = nil
        aiGoing = nil
        aiSheet = nil
        aiAnswerWaits = nil
        aiNotice = nil
        toast = nil
    }

    private func storeDidApply(_ patch: Patch) {
        defer {
            tour?.didChange()
            scheduleGuideUpdate()
        }
        // Canvas added or removed (merge, import, delete, or their undo): stay on a canvas
        // that exists, preferring the one the change is about.
        // Someone else's edit in a live session (M46) never moves this person to its canvas.
        let remote = store.applyingRemote
        if patch.isEmpty { hideOrShowTexts() }
        if store.replacingWhole, store.ai.sealed {
            dropAIContent()
            closeForLock()
        }
        let ended = !committingOwnPatch && endEditingWithoutAPlace(patch)
        // Read whole (opening, Revert To Saved, a read-only document's change on disk): every
        // window redraws, whichever tab it shows; one whose tab is gone shows the first.
        let whole = store.replacingWhole
        if whole, store.canvas(canvasID) == nil, let first = store.model.canvasOrder.first {
            canvasID = first
            selection = Selection(canvas.root)
            edit = nil
            mode = .select
            rebuildScene()
            onSceneChange?(false)
            if ended { onEditChange?(nil) }
            return
        }
        if patch.changesCanvasSet {
            // Nor does any change move a person who is typing (D882): one that comes from another
            // device through the file names the canvas to show too.
            if store.canvas(canvasID) == nil
                || (patch.canvases[patch.canvasID]?.after != nil && !committingOwnPatch && !remote && edit == nil
                    && popoverDraft == nil)
            {
                let target = store.canvas(patch.canvasID) != nil ? patch.canvasID : store.model.canvasOrder.first
                if let target, target != canvasID {
                    canvasID = target
                    selection = Selection(canvas.root)
                    edit = nil
                    mode = .select
                    rebuildScene()
                    onSceneChange?(false)
                    if ended { onEditChange?(nil) }
                    return
                }
            }
        }
        // A change to the canvas shown redraws it, whichever canvas the change is focused on (a
        // merge from disk focuses the first).
        let aboutThis = patch.canvasID == canvasID
        guard whole || aboutThis || patch.canvases[canvasID] != nil, !committingOwnPatch
        else {
            if ended { onEditChange?(nil) }
            return
        }
        if !remote, aboutThis, let s = patch.selectionAfter {
            let c = canvas
            let valid = s.nodes.filter { c.nodes[$0] != nil }
            if c.nodes[s.primary] != nil {
                selection = Selection(primary: s.primary, nodes: valid)
            } else if let first = valid.first {
                selection = Selection(primary: first, nodes: valid)
            }
        }
        if canvas.nodes[selection.primary] == nil { selection = Selection(canvas.root) }
        if case .zone(let z)? = selectedElement, !canvas.zones.contains(where: { $0.id == z }) { selectedElement = nil }
        if !zoneGroup.isEmpty {
            let zones = Set(canvas.zones.map(\.id))
            zoneGroup.removeAll { !zones.contains($0) }
        }
        if ended { onEditChange?(nil) }
        rebuildScene()
        onSceneChange?(true)
        // The camera follows only the window the change is focused on.
        if !remote, whole || aboutThis { onReveal?(selection.primary) }
    }

    func rebuildScene() {
        sceneRevision &+= 1
        // Element sessions (labels, titles) carry their source node for context only; the
        // topic itself isn't being edited.
        let state: SceneBuilder.EditingState? = edit.flatMap {
            $0.element == nil ? .init(node: $0.node, text: $0.text) : nil
        }
        let s = signposter.beginInterval("scene")
        scene = builder.build(canvas, env: styleEnvironment, editing: state, view: currentViewState())
        // A canvas whose type didn't load would be laid out as a mind map: only its paper is
        // drawn, under the read-only notice (OPN-297).
        if canvasTypeDidntLoad {
            var empty = Scene()
            empty.theme = scene.theme
            empty.canvasColor = scene.canvasColor
            empty.grid = scene.grid
            scene = empty
        }
        // A relationship label grows with the live text while it's edited.
        if let e = edit, case .relationship(let id) = e.element,
            let i = scene.relationships.firstIndex(where: { $0.relationship.id == id })
        {
            scene.relationships[i].relationship.label = e.text
            scene.placeTitlesAgain()
        }
        signposter.endInterval("scene", s)
    }

    // MARK: Selection

    public func select(_ id: NodeID, extend: Bool = false) {
        guard canvas.nodes[id] != nil else { return }
        if mode == .edit { commitEdit() }
        selection = extend ? selection.extended(with: id) : Selection(id)
        selectedElement = nil
        legendSelected = false
        onSceneChange?(false)
        onReveal?(id)
    }

    public func setSelection(_ s: Selection) {
        selection = s
        legendSelected = false
        onSceneChange?(false)
    }

    func navigate(_ dir: NavigationDirection, extend: Bool) {
        var centers = scene.nodes.mapValues(\.frame.center)
        // A topic drawn as a box of compartments (a class) is reached at its header, above
        // its members, rather than at the middle of the box (OPN-138). Its members are
        // reached at the box's middle too, so ↑ ↓ step through the rows whatever their widths.
        var boxes: [NodeID: CGRect] = [:]
        for case .compartments(let id, let dividers, _, _, _, _, _) in scene.decor {
            guard let f = scene.nodes[id]?.frame.rect, let header = dividers.first else { continue }
            centers[id] = CGPoint(x: f.midX, y: f.minY + header / 2)
            boxes[id] = f
        }
        if !boxes.isEmpty {
            for (member, owner) in canvas.compartmentOwners() {
                guard let box = boxes[owner], let c = centers[member] else { continue }
                centers[member] = CGPoint(x: box.midX, y: c.y)
            }
        }
        guard let next = SpatialNavigation.next(from: selection.primary, direction: dir, centers: centers) else {
            return
        }
        select(next, extend: extend)
    }

    // MARK: Editing

    /// Space: edit keeping the text, caret at the end.
    public func beginEditing(_ id: NodeID? = nil, selectAll: Bool = false) {
        let id = id ?? selection.primary
        guard let node = canvas.nodes[id] else { return }
        selection = Selection(id)
        selectedElement = nil
        var session = EditSession(node: id, text: node.text, selectAll: selectAll)
        session.marks = node.marks
        edit = session
        mode = .edit
        onEditChange?(edit)
        onReveal?(id)
    }

    /// Typing over a selected node replaces its text, starting with `input`.
    public func beginEditing(replacingWith input: String) {
        let id = selection.primary
        guard canvas.nodes[id] != nil else { return }
        selection = Selection(id)
        edit = EditSession(node: id, text: "", selectAll: false, pendingInput: input)
        mode = .edit
        rebuildScene()
        onSceneChange?(false)
        onEditChange?(edit)
    }

    /// The editor reports every text change; the node grows live and the map reflows.
    public func editorTextDidChange(_ text: String, marks: [TextMark]? = nil) {
        guard var e = edit, e.text != text || (marks != nil && marks != e.marks) else { return }
        e.text = text
        if let marks { e.marks = marks }
        e.pendingInput = nil
        e.typed = true
        typedCount += 1
        edit = e
        updateSlashFromEditor(text)
        rebuildScene()
        onSceneChange?(true)
    }

    /// Return / Esc: commit and return to Select on the same node.
    public func commitEdit() {
        guard let e = edit else { return }
        // A new topic (its default text was selected) may get ideas after a pause.
        defer { if e.selectAll && e.element == nil { scheduleIdleSuggestion(for: e.node) } }
        edit = nil
        mode = .select
        if let element = e.element {
            commitElementText(element, e.text.trimmingCharacters(in: .whitespacesAndNewlines))
            if let next = e.then {
                selectedElement = nil
                beginEditing(next, selectAll: true)
            }
            return
        }
        var text = e.text
        while let last = text.last, last.isWhitespace { text.removeLast() }
        if umlAutoFormat { text = Self.formatUMLMember(text) }
        let old = canvas.nodes[e.node]?.text ?? ""
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let fallback =
                e.node == canvas.root
                ? "Central Topic" : defaultTopicText(type: canvas.type, depth: canvas.depth(of: e.node))
            text = old.isEmpty ? fallback : old
        }
        selection = Selection(e.node)
        onEditChange?(nil)
        let marks = e.marks.filter { !$0.isPlain && $0.length > 0 && $0.start + $0.length <= (text as NSString).length }
        let oldMarks = canvas.nodes[e.node]?.marks ?? []
        slash = nil
        if text != old || marks != oldMarks {
            let protocolLabel = defaultProtocolLabel(for: e.node, text: text)
            perform("Typing") {
                $0.setText(e.node, text)
                $0.update(e.node) {
                    $0.marks = marks
                    if let protocolLabel { $0.edgeLabel = protocolLabel }
                }
            }
        } else {
            rebuildScene()
            onSceneChange?(true)
        }
    }

    // MARK: Keyboard

    func rebuildLookup() {
        lookup = registry.lookupTable(profile: profile, custom: customBindings)
    }

    public var activeScope: Scope {
        switch mode {
        case .select:
            viewMode == .gantt && ganttFocused ? .gantt : outlineFocused ? .outline : legendActive ? .legend : .canvas
        case .edit: .editor
        case .connect: .connect
        }
    }

    /// Resolves a chord in the current mode.
    public func command(for chord: KeyChord) -> CommandID? {
        // The outline's own keys win there; everything else works as on the canvas.
        if activeScope == .outline, let id = lookup[.outline]?[chord] ?? lookup[.canvas]?[chord] { return id }
        // The Gantt's own keys win; a few topic commands (to-do, priority, delete, palette,
        // Task…) work there too. Canvas navigation and creation don't.
        if activeScope == .gantt {
            if let id = lookup[.gantt]?[chord] { return id }
            if let id = lookup[.canvas]?[chord], Self.ganttPassThrough.contains(id) { return id }
            return lookup[.global]?[chord]
        }
        // The selected legend's keys win; everything else works as on the canvas.
        if activeScope == .legend {
            return lookup[.legend]?[chord] ?? lookup[.canvas]?[chord] ?? lookup[.global]?[chord]
        }
        return lookup[activeScope]?[chord] ?? lookup[.global]?[chord]
    }

    /// A Gantt-scope command bound to this chord (the Gantt claims these before the menus).
    public func ganttCommand(for chord: KeyChord) -> CommandID? { lookup[.gantt]?[chord] }

    /// Bindings as resolved under the current profile (for menus, hints, cheat sheet).
    public func bindings(for id: CommandID) -> [KeyChord] {
        registry.bindings(for: id, profile: profile, custom: customBindings)
    }

    public enum KeyResult: Equatable {
        case handled
        /// Not a command; start editing and feed this key to the editor.
        case beginTyping
        case ignored
    }

    /// Select-mode key handling. The view calls this for every key down. `isRepeat`: a held key's, or
    /// one that may be.
    public func handleKey(_ chord: KeyChord, characters: String?, isRepeat: Bool = false) -> KeyResult {
        if !hasPressedKey { hasPressedKey = true }
        if tip != nil { tip = nil }
        if aiConsent != nil, present == nil { return handleConsentKey(chord, isRepeat: isRepeat) ? .handled : .ignored }
        if palette != nil { return handlePaletteKey(chord, characters: characters) ? .handled : .ignored }
        if jump != nil { return handleJumpKey(chord, characters: characters) ? .handled : .ignored }
        if present != nil, mode == .select {
            // ⌘-chords (⌘Z, ⌘S …) still work while presenting.
            if chord.modifiers.contains(.command), let id = command(for: chord), perform(id) { return .handled }
            return handlePresentKey(chord, characters: characters) ? .handled : .ignored
        }
        if !keptTexts.isEmpty { return handleKeptTextKey(chord) }
        if convert != nil { return handleConvertKey(chord, characters: characters) ? .handled : .ignored }
        if mapShot != nil { return handleMapShotKey(chord) ? .handled : .ignored }
        aiNotice = nil
        if ghosts != nil, handleGhostKey(chord) { return .handled }
        // Esc climbs out of Focus, then leaves ZEN, before collapsing the selection.
        if chord.key == .escape, chord.modifiers.isEmpty, mode == .select, selectedElement == nil, slash == nil,
            !legendActive
        {
            if focusRoot != nil {
                climbFocus()
                return .handled
            }
            if zen {
                toggleZen()
                return .handled
            }
        }
        if let s = slash, !s.inEditor { return handleSlashKey(chord, characters: characters) ? .handled : .ignored }
        if mode == .connect { return handleConnectKey(chord, characters: characters) ? .handled : .ignored }
        if selectedElement != nil, let r = handleElementKey(chord) { return r }
        if let id = command(for: chord) {
            // A topic command takes the keyboard back from the legend.
            if legendActive, registry[id]?.scope == .canvas { deselectLegend() }
            if perform(id) { return .handled }
            if canPerform(id) == false, registry[id]?.standardAction != nil { return .ignored }
        }
        let typed = chord.modifiers.subtracting(.shift).isEmpty
        if mode == .select, typed, profile.typingReplacesSelection, let c = characters, !c.isEmpty,
            c.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }),
            !c.unicodeScalars.contains(where: { $0.value >= 0xF700 && $0.value <= 0xF8FF })
        {
            if legendActive { deselectLegend() }
            return .beginTyping
        }
        return .ignored
    }

    // MARK: Toasts

    public func showToast(_ text: String) {
        toastSerial += 1
        toast = Toast(text: text, serial: toastSerial)
        let serial = toastSerial
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2.4))
            if self?.toast?.serial == serial { self?.toast = nil }
        }
    }

    /// What AI says in a toast: not over Present, whose end it waits for, the last of it only; how far
    /// a request is (`progress`) isn't said then. Nothing that was asked for before the document was
    /// sealed, `seals` being `aiSeals` at that time.
    func sayAI(_ text: String, progress: Bool = false, since seals: Int? = nil) {
        guard seals == nil || seals == aiSeals else { return }
        guard present == nil else {
            if !progress { aiToastWaits = text }
            return
        }
        showToast(text)
        toast?.source = progress ? .aiProgress : .ai
    }

    /// Something AI made, and the canvas it was asked for on.
    private struct AILanding {
        var canvas: CanvasID
        var isTranscript: Bool
        var land: @MainActor (CanvasController) -> Void
    }

    /// Puts what AI made for `asked`, the canvas it was asked for on, into the document with `land`: now,
    /// or once Present ends, as it would change the slides, the canvas they're of, or open a report over
    /// them. Not if the document is sealed first, nor if that canvas is gone, which is said. Another one
    /// may be shown by then: `land` goes by `asked`, as topics of two canvases can have the same id.
    func landAI(
        on asked: CanvasID, isTranscript: Bool = false, _ land: @escaping @MainActor (CanvasController) -> Void
    ) {
        put(AILanding(canvas: asked, isTranscript: isTranscript, land: land))
    }

    private func put(_ l: AILanding) {
        guard present == nil else { return aiLandings.append(l) }
        guard store.canvas(l.canvas) != nil else {
            return sayAI(Loc.t("The canvas is gone, so what was made for it wasn’t added."))
        }
        l.land(self)
    }

    /// Present is over, and the canvas is back as it was.
    func landWaitingAI() {
        let waiting = aiLandings
        aiLandings = []
        waiting.forEach(put)
    }

    /// `perform` on canvas `id`, whichever is shown. False when that canvas is gone, or the edit is
    /// turned away.
    @discardableResult
    func perform(_ actionName: String, on id: CanvasID, _ body: (inout CanvasEditor) -> Void) -> Bool {
        if id == canvasID { return perform(actionName, body) != nil }
        guard let c = store.canvas(id) else { return false }
        var e = CanvasEditor(c)
        body(&e)
        let patch = e.patch(actionName: actionName)
        return patch.isEmpty || commitOwn(patch)
    }

    /// Nothing of AI's shows over Present, which other people may be watching: its views look at
    /// `present`, and its toast and the consent sheet are put away here and brought back.
    private func presentBeganOrEnded() {
        if present != nil {
            if let t = toast, t.source != .app {
                if t.source == .ai { aiToastWaits = t.text }
                toast = nil
            }
            keepConsentInSight()
            return
        }
        aiAnswerSeen()
        if let text = aiToastWaits {
            aiToastWaits = nil
            sayAI(text)
        }
        // Once the views are back.
        if aiConsent != nil { Task { @MainActor [weak self] in self?.keepConsentInSight() } }
    }
}
