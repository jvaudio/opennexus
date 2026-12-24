/// What an entity relationship diagram's Mermaid import says it didn't keep (OPN-139, OPN-352),
/// in the import report, and what its export doesn't, in the export sheet (D780). Made here, as
/// `StateDiagramReport` is, so each line has a key in the String Catalog.
public enum ERDiagramReport {
    public static var styling: String { CoreText.t("Mermaid styling and direction") }
    public static var accessibility: String { CoreText.t("Mermaid accessibility title and description") }
    /// `subgraph … end`: a group of entities, which this type doesn't draw.
    public static var subgraph: String { CoreText.t("ER diagram subgraphs (their entities are kept)") }
    /// Anything else the text says.
    public static var statement: String { CoreText.t("ER diagram statement") }
    /// Export: Mermaid joins entities, so an end on a column is written on its entity.
    public static var columnEnd: String { CoreText.t("Column a relationship ends on (it ends on the entity)") }
}
