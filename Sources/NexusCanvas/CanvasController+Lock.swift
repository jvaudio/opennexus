import Foundation
import NexusKeys
import NexusScene

extension CanvasController {
    /// The document was locked: what shows its content besides the canvases themselves goes, or could
    /// put something into the placeholder. The views that draw the canvases (the Outline, the Gantt, the
    /// minimap, the Format panel, Present) show the placeholder like the canvas does. Popovers are the
    /// host's (`onLocked`), and texts being typed are `hideOrShowTexts`'.
    func closeForLock() {}

    // MARK: Commands from outside (Shortcuts, Siri)

    /// Why a command from outside the app doesn't run now: the consent sheet asks about the map as the
    /// person saw it, and a locked document takes nothing. Nil when it runs.
    public var outsideRefusal: String? {
        if store.isLocked { return Loc.t("This map is locked. Open it with its password first.") }
        return consentRefusal
    }

    /// The consent sheet's part of it.
    public var consentRefusal: String? {
        nil
    }

    /// Runs `id` as Shortcuts asks for it; `window` runs the commands that are the window's. Why it
    /// didn't, or nil.
    public func runFromOutside(_ id: CommandID, window: (CommandID) -> Void) -> String? {
        if let why = outsideRefusal { return why }
        if !perform(id) { window(id) }
        return nil
    }
}
