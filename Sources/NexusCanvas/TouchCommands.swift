import NexusKeys

/// The iPad's and iPhone's command lists (M47b). NexusTouch runs them; they're declared here,
/// beside the controller, so the package tests read the same lists on the Mac, where
/// NexusTouch compiles to nothing.
public enum TouchCommands {
    /// The commands a document's screen runs rather than the controller (the Mac's window
    /// commands, less Move to New Window, D399, and saving and installing starters, D475).
    /// Open Xmind File… opens the picker Home's entry opens (OPN-292).
    public static let window: Set<CommandID> = [
        .newCanvas, .inspector, .importFile, .openXmind, .setPassword, .recoverySnapshots, .renameCanvas,
        .duplicateCanvas, .deleteCanvas, .copyCanvas, .pasteCanvas, .saveCanvasAsDocument, .mergeDocuments,
        .printDocument, .export, .exportHTML, .shareLink, .manageShareLinks, .mapShot, .splitByBranch, .nextPanel,
        .previousPanel, .syncHistory, .resolveConflicts, .mergeConflictCopies, .collaborate, .joinSession,
    ]
}
