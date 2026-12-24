/// What a class diagram's Mermaid export says it didn't keep (D881), in the export sheet. Made
/// here, as `ERDiagramReport` is, so the line has a key in the String Catalog.
public enum ClassDiagramReport {
    /// Mermaid joins classes, so an end on a member is written on its class.
    public static var memberEnd: String { CoreText.t("Member a relationship ends on (it ends on the class)") }
}
