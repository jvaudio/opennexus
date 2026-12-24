/// What a state machine's Mermaid import says it didn't keep (OPN-140), in the import report.
/// Made here, where user-facing text below the interface is looked up (`CoreText`), so each
/// line has a key in the String Catalog.
public enum StateDiagramReport {
    public static var styling: String { CoreText.t("Mermaid styling and direction") }
    public static var clicks: String { CoreText.t("Mermaid styling and click handlers") }
    public static var accessibility: String { CoreText.t("Mermaid accessibility title and description") }
    /// `--` between a composite state's concurrent regions, which import as one.
    public static var regions: String { CoreText.t("State diagram concurrent regions") }
    /// A boundary has no note.
    public static var compositeNote: String { CoreText.t("Note on a composite state") }
    /// Anything else the text says.
    public static var statement: String { CoreText.t("State diagram statement") }
}
