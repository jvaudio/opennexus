#if os(macOS)
import AppKit
import NexusScene
import SwiftUI

/// The canvas plus its floating chrome: state pill and hints (bottom-left), toast (top
/// centre) and the ⌘-hold cheat sheet (centre). Overlays are sized to their content so
/// the canvas keeps every pixel it can for the mouse.
public final class CanvasHostView: NSView {
    /// The AI panel (a keyboard focus region, F6).
    public private(set) var aiPanelView: NSView?
    public let canvasView: CanvasView
    /// The Gantt view (⌘4, M11): above the canvas, below every overlay.
    public let ganttView: GanttView
    private var presentHost: NSView?
    private var overlays: [NSView] = []

    /// Overlays follow the canvas theme (light chrome on a light map, dark on a dark one),
    /// not the system appearance.
    private func syncAppearance(_ controller: CanvasController) {
        let dark = withObservationTracking {
            controller.theme.isDark
        } onChange: { [weak self, weak controller] in
            DispatchQueue.main.async {
                guard let self, let controller else { return }
                self.syncAppearance(controller)
            }
        }
        let a = NSAppearance(named: dark ? .darkAqua : .aqua)
        // The canvas view too, so views anchored inside it (slash menu, prompt bar, ghost
        // hints) inherit it.
        for v in overlays + subviews.filter({ $0 is NSHostingView<CanvasStatusBar> }) + [canvasView] {
            v.appearance = a
        }
    }
    /// The window shows or hides its chrome and the presenter view.
    public var onPresentChange: ((Bool) -> Void)?

    public init(controller: CanvasController) {
        canvasView = CanvasView(controller: controller)
        ganttView = GanttView(controller: controller)
        super.init(frame: .zero)
        canvasView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(canvasView)

        let status = NSHostingView(rootView: CanvasStatusBar(controller: controller))
        let toast = NSHostingView(rootView: ToastView(controller: controller))
        let cheat = NSHostingView(rootView: CheatSheetView(controller: controller))
        // Technical-canvas panels (M4). Each sizes to its content, so it's empty when hidden.
        let dfd = NSHostingView(rootView: DFDPanelView(controller: controller))
        let crumb = NSHostingView(rootView: LevelBreadcrumbView(controller: controller))
        let violation = NSHostingView(rootView: ViolationCardView(controller: controller))
        let threatCard = NSHostingView(rootView: ThreatSuggestionCard(controller: controller))
        let table = NSHostingView(rootView: ThreatTableView(controller: controller))
        let icons = NSHostingView(rootView: IconLibraryView(controller: controller))
        let convert = NSHostingView(rootView: ConvertSheetView(controller: controller))
        // Views and navigation (M5).
        let nav = NSHostingView(rootView: NavigationPanelView(controller: controller))
        let filter = NSHostingView(rootView: FilterBarView(controller: controller))
        let focus = NSHostingView(rootView: FocusBreadcrumbView(controller: controller))
        let counts = NSHostingView(rootView: CountsControl(controller: controller))
        let zenCount = NSHostingView(rootView: ZenCountView(controller: controller))
        let palette = NSHostingView(rootView: PaletteView(controller: controller))
        let jump = NSHostingView(rootView: JumpView(controller: controller))
        let present = NSHostingView(rootView: PresentOverlayView(controller: controller))
        // On-device AI (M6).
        // The AI panel, or the guide in its place (M41).
        let aiPanel = NSHostingView(rootView: TrailingPanelView(controller: controller))
        aiPanelView = aiPanel
        let aiSheet = NSHostingView(rootView: AISheetView(controller: controller))
        aiPanel.sizingOptions = [.intrinsicContentSize]
        // Files (M7).
        let exportSheet = NSHostingView(rootView: ExportSheetView(controller: controller))
        let printSheet = NSHostingView(rootView: PrintSheetView(controller: controller))
        let mergeSheet = NSHostingView(rootView: MergeSheetView(controller: controller))
        let passwordSheet = NSHostingView(rootView: PasswordSheetView(controller: controller))
        let reportSheet = NSHostingView(rootView: ImportReportView(controller: controller))
        let snapshotSheet = NSHostingView(rootView: SnapshotsSheetView(controller: controller))
        let shotBar = NSHostingView(rootView: MapShotBar(controller: controller))
        let shotHint = NSHostingView(rootView: MapShotHintHost(controller: controller))
        let taskSheet = NSHostingView(rootView: TaskEditorSheetView(controller: controller))
        // Share links (M44).
        let shareSheet = NSHostingView(rootView: ShareSheetView(controller: controller))
        let shareNotice = NSHostingView(rootView: ShareNoticeView(controller: controller))
        let linksSheet = NSHostingView(rootView: ManageLinksView(controller: controller))
        // Sync (M45).
        let resolveSheet = NSHostingView(rootView: ResolveConflictsView(controller: controller))
        let historySheet = NSHostingView(rootView: SyncHistoryView(controller: controller))
        let copiesNotice = NSHostingView(rootView: ConflictCopiesNotice(controller: controller))
        // Live co-editing (M46).
        let collabSheet = NSHostingView(rootView: CollabSheetView(controller: controller))
        let joinSheet = NSHostingView(rootView: JoinSheetView(controller: controller))
        let collabNotice = NSHostingView(rootView: CollabNoticeView(controller: controller))
        let passwordGone = NSHostingView(rootView: PasswordGoneView(controller: controller))
        let keptText = NSHostingView(rootView: KeptTextView(controller: controller))
        let askedCapture = NSHostingView(rootView: AskedCaptureView(controller: controller))
        let fileSheets: [NSView] = [
            exportSheet, printSheet, mergeSheet, passwordSheet, reportSheet, snapshotSheet, taskSheet, shareSheet,
            shareNotice, linksSheet, resolveSheet, historySheet, copiesNotice, collabSheet, joinSheet, collabNotice,
            keptText, askedCapture, passwordGone,
        ]
        // Onboarding (M8).
        let tourBar = NSHostingView(rootView: TourOverlay(controller: controller, part: .bar))
        let tourPill = NSHostingView(rootView: TourOverlay(controller: controller, part: .pill))
        let tourFinish = NSHostingView(rootView: TourOverlay(controller: controller, part: .finish))
        let tipHost = NSHostingView(rootView: TipView(controller: controller))
        let onboarding: [NSView] = [tourBar, tourPill, tourFinish, tipHost]
        // Each overlay is a named group for assistive apps (M10 audit: unnamed hosting views
        // are "missing useful accessibility information").
        let named: [(NSView, String)] = [
            (status, Loc.t("Mode and keys")), (toast, Loc.t("Notification")), (cheat, Loc.t("Shortcut cheat sheet")),
            (dfd, Loc.t("Data flow levels")), (crumb, Loc.t("Level breadcrumb")),
            (violation, Loc.t("Data flow rule check")),
            (threatCard, Loc.t("Threat suggestions")), (table, Loc.t("Threat table")), (icons, Loc.t("Icon library")),
            (convert, Loc.t("Convert diagram type")), (nav, Loc.t("Navigation")), (filter, Loc.t("Filter")),
            (focus, Loc.t("Focus breadcrumb")),
            (counts, Loc.t("Zoom and topic count")), (zenCount, Loc.t("Focus timer")),
            (palette, Loc.t("Command palette")),
            (jump, Loc.t("Quick jump")), (present, Loc.t("Presentation")), (aiPanel, Loc.t("AI panel")),
            (aiSheet, "AI"),
            (exportSheet, Loc.t("Export")), (printSheet, Loc.t("Print")), (mergeSheet, Loc.t("Merge documents")),
            (passwordSheet, Loc.t("Password")), (reportSheet, Loc.t("Import report")),
            (snapshotSheet, Loc.t("Recovery snapshots")), (taskSheet, Loc.t("Task")),
            (shareSheet, Loc.t("Share Link")), (shareNotice, Loc.t("Share Link")), (linksSheet, Loc.t("Share Links")),
            (resolveSheet, Loc.t("Resolve Conflicts")), (historySheet, Loc.t("Sync History")),
            (copiesNotice, Loc.t("Merge Conflicting Copies")), (collabSheet, Loc.t("Collaborate")),
            (joinSheet, Loc.t("Join Session")), (collabNotice, Loc.t("Collaborate")),
            (keptText, Loc.t("Your text was kept")), (askedCapture, Loc.t("Capture")),
            (passwordGone, Loc.t("Password")),
            (shotBar, Loc.t("Map Shot")), (shotHint, Loc.t("Map Shot hint")), (tourBar, Loc.t("Tutorial")),
            (tourPill, Loc.t("Tutorial paused")),
            (tourFinish, Loc.t("Tutorial finished")), (tipHost, Loc.t("Tip")),
        ]
        for (v, name) in named { v.setAccessibilityLabel(Loc.t(name)) }
        aiSheet.sizingOptions = [.intrinsicContentSize]
        present.isHidden = true
        // Pinned to all edges: its (often empty) content must not size the host.
        present.sizingOptions = []
        presentHost = present
        let all: [NSView] =
            [
                present, status, toast, dfd, crumb, violation, threatCard, table, icons, nav, filter, focus, counts,
                zenCount, aiPanel, convert, aiSheet, palette, jump, cheat, shotBar, shotHint,
            ] + fileSheets + onboarding
        for h in all {
            h.translatesAutoresizingMaskIntoConstraints = false
            addSubview(h)
        }
        status.sizingOptions = [.intrinsicContentSize]
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        cheat.sizingOptions = [.intrinsicContentSize]
        toast.sizingOptions = [.intrinsicContentSize]
        dfd.sizingOptions = [.intrinsicContentSize]
        crumb.sizingOptions = [.intrinsicContentSize]
        violation.sizingOptions = [.intrinsicContentSize]
        threatCard.sizingOptions = [.intrinsicContentSize]
        table.sizingOptions = [.intrinsicContentSize]
        // Docked edge to edge: the window's width wins over the table's own.
        table.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        table.setContentHuggingPriority(.defaultLow, for: .horizontal)
        icons.sizingOptions = [.intrinsicContentSize]
        convert.sizingOptions = [.intrinsicContentSize]
        filter.sizingOptions = [.intrinsicContentSize]
        focus.sizingOptions = [.intrinsicContentSize]
        counts.sizingOptions = [.intrinsicContentSize]
        zenCount.sizingOptions = [.intrinsicContentSize]
        palette.sizingOptions = [.intrinsicContentSize]
        jump.sizingOptions = [.intrinsicContentSize]
        nav.sizingOptions = [.intrinsicContentSize]
        NSLayoutConstraint.activate([
            present.leadingAnchor.constraint(equalTo: leadingAnchor),
            present.trailingAnchor.constraint(equalTo: trailingAnchor),
            present.topAnchor.constraint(equalTo: topAnchor),
            present.bottomAnchor.constraint(equalTo: bottomAnchor),
            nav.leadingAnchor.constraint(equalTo: leadingAnchor),
            nav.topAnchor.constraint(equalTo: topAnchor),
            nav.bottomAnchor.constraint(equalTo: bottomAnchor),
            filter.centerXAnchor.constraint(equalTo: centerXAnchor),
            filter.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            focus.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            focus.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            counts.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            counts.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16),
            zenCount.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),
            zenCount.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -20),
            palette.centerXAnchor.constraint(equalTo: centerXAnchor),
            palette.topAnchor.constraint(equalTo: topAnchor, constant: 70),
            aiPanel.trailingAnchor.constraint(equalTo: trailingAnchor),
            aiPanel.topAnchor.constraint(equalTo: topAnchor),
            aiPanel.bottomAnchor.constraint(equalTo: bottomAnchor),
            aiSheet.centerXAnchor.constraint(equalTo: centerXAnchor),
            aiSheet.centerYAnchor.constraint(equalTo: centerYAnchor),
            jump.centerXAnchor.constraint(equalTo: centerXAnchor),
            jump.topAnchor.constraint(equalTo: topAnchor, constant: 70),
        ])
        overlays = all.filter { $0 !== status }
        syncAppearance(controller)
        controller.onPresent = { [weak self, weak controller] on in
            self?.presentHost?.isHidden = !on
            self?.onPresentChange?(on)
            if !on { controller?.refreshView() }
        }
        for v in fileSheets {
            if let h = v as? NSHostingView<ExportSheetView> { h.sizingOptions = [.intrinsicContentSize] }
            if let h = v as? NSHostingView<PrintSheetView> { h.sizingOptions = [.intrinsicContentSize] }
            if let h = v as? NSHostingView<MergeSheetView> { h.sizingOptions = [.intrinsicContentSize] }
            if let h = v as? NSHostingView<PasswordSheetView> { h.sizingOptions = [.intrinsicContentSize] }
            if let h = v as? NSHostingView<ImportReportView> { h.sizingOptions = [.intrinsicContentSize] }
            if let h = v as? NSHostingView<SnapshotsSheetView> { h.sizingOptions = [.intrinsicContentSize] }
            if let h = v as? NSHostingView<TaskEditorSheetView> { h.sizingOptions = [.intrinsicContentSize] }
            if let h = v as? NSHostingView<ShareSheetView> { h.sizingOptions = [.intrinsicContentSize] }
            if let h = v as? NSHostingView<ShareNoticeView> { h.sizingOptions = [.intrinsicContentSize] }
            if let h = v as? NSHostingView<ManageLinksView> { h.sizingOptions = [.intrinsicContentSize] }
            if let h = v as? NSHostingView<ResolveConflictsView> { h.sizingOptions = [.intrinsicContentSize] }
            if let h = v as? NSHostingView<SyncHistoryView> { h.sizingOptions = [.intrinsicContentSize] }
            if let h = v as? NSHostingView<ConflictCopiesNotice> { h.sizingOptions = [.intrinsicContentSize] }
            if let h = v as? NSHostingView<CollabSheetView> { h.sizingOptions = [.intrinsicContentSize] }
            if let h = v as? NSHostingView<JoinSheetView> { h.sizingOptions = [.intrinsicContentSize] }
            if let h = v as? NSHostingView<CollabNoticeView> { h.sizingOptions = [.intrinsicContentSize] }
            if let h = v as? NSHostingView<KeptTextView> { h.sizingOptions = [.intrinsicContentSize] }
            if let h = v as? NSHostingView<AskedCaptureView> { h.sizingOptions = [.intrinsicContentSize] }
            if let h = v as? NSHostingView<PasswordGoneView> { h.sizingOptions = [.intrinsicContentSize] }
            NSLayoutConstraint.activate([
                v.centerXAnchor.constraint(equalTo: centerXAnchor),
                v.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])
        }
        for h in [tourBar, tourPill, tourFinish] { h.sizingOptions = [.intrinsicContentSize] }
        tipHost.sizingOptions = [.intrinsicContentSize]
        NSLayoutConstraint.activate([
            tourBar.centerXAnchor.constraint(equalTo: centerXAnchor),
            tourBar.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -70),
            tourPill.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            tourPill.topAnchor.constraint(equalTo: topAnchor, constant: 20),
            tourFinish.centerXAnchor.constraint(equalTo: centerXAnchor),
            tourFinish.centerYAnchor.constraint(equalTo: centerYAnchor),
            tipHost.centerXAnchor.constraint(equalTo: centerXAnchor),
            tipHost.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -72),
        ])
        shotBar.sizingOptions = [.intrinsicContentSize]
        shotHint.sizingOptions = [.intrinsicContentSize]
        NSLayoutConstraint.activate([
            shotBar.centerXAnchor.constraint(equalTo: centerXAnchor),
            shotBar.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -40),
            shotHint.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
            shotHint.topAnchor.constraint(equalTo: topAnchor, constant: 20),
        ])
        NSLayoutConstraint.activate([
            dfd.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            dfd.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            icons.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            icons.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            crumb.centerXAnchor.constraint(equalTo: centerXAnchor),
            crumb.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            violation.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            violation.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -64),
            threatCard.centerXAnchor.constraint(equalTo: centerXAnchor),
            threatCard.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            table.leadingAnchor.constraint(equalTo: leadingAnchor),
            table.trailingAnchor.constraint(equalTo: trailingAnchor),
            table.bottomAnchor.constraint(equalTo: bottomAnchor),
            convert.centerXAnchor.constraint(equalTo: centerXAnchor),
            convert.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        let minimap = MinimapView()
        minimap.canvas = canvasView
        minimap.isHidden = true
        minimap.translatesAutoresizingMaskIntoConstraints = false
        addSubview(minimap)
        canvasView.minimap = minimap
        NSLayoutConstraint.activate([
            minimap.trailingAnchor.constraint(equalTo: canvasView.trailingAnchor, constant: -16),
            minimap.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -64),
            minimap.widthAnchor.constraint(equalToConstant: MinimapView.size.width),
            minimap.heightAnchor.constraint(equalToConstant: MinimapView.size.height),
        ])
        NSLayoutConstraint.activate([
            canvasView.leadingAnchor.constraint(equalTo: leadingAnchor),
            // The AI panel takes its width from the canvas (it's zero wide when hidden).
            canvasView.trailingAnchor.constraint(equalTo: aiPanel.leadingAnchor),
            canvasView.topAnchor.constraint(equalTo: topAnchor),
            canvasView.bottomAnchor.constraint(equalTo: bottomAnchor),
            status.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            status.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16),
            // Bounded, so the hints can drop from the end rather than run under the zoom
            // control on a narrow canvas.
            status.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),
            toast.centerXAnchor.constraint(equalTo: centerXAnchor),
            toast.topAnchor.constraint(equalTo: topAnchor, constant: 20),
            cheat.centerXAnchor.constraint(equalTo: centerXAnchor),
            cheat.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        ganttView.translatesAutoresizingMaskIntoConstraints = false
        ganttView.isHidden = true
        addSubview(ganttView, positioned: .above, relativeTo: canvasView)
        NSLayoutConstraint.activate([
            ganttView.leadingAnchor.constraint(equalTo: canvasView.leadingAnchor),
            ganttView.trailingAnchor.constraint(equalTo: canvasView.trailingAnchor),
            ganttView.topAnchor.constraint(equalTo: topAnchor),
            ganttView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    /// Shows the Gantt over the canvas (⌘4) or hides it again.
    public func showGantt(_ on: Bool) {
        ganttView.isHidden = !on
        // Hidden, so VoiceOver reads the Gantt rows, not the topics behind them.
        canvasView.isHidden = on
    }

    required init?(coder: NSCoder) { fatalError() }
}
#endif
