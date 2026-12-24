import NexusCore

/// Interface code a diagram type turns on by naming it (`DiagramDescriptor.chrome`, a
/// package's `chrome`; OPN-136): panels, cards and keys that are one kind of diagram's
/// feature. The canvas asks its type's chrome and never its id, so a new type picks existing
/// chrome in its package; new chrome is added here and named in `DiagramKit.chromeIDs` (a
/// test holds the two lists together). The views and key handlers stay where they were; each
/// asks the flag it needs.
public struct DiagramChrome: Sendable, Equatable {
    /// What a recent document's card says under its title (Home); nil says its type and
    /// topic count.
    public enum RecentDetail: Sendable, Equatable {
        /// "Data Flow · 3 canvases": how many levels it has.
        case dataFlowCanvases
        /// "Threat Model · 2 open threats".
        case openThreats
    }

    /// A boundary with a meaning of the type's own, by its `Boundary.meaning`.
    public enum BoundaryKind: String, Sendable {
        case subnet, zone
        case enterprise, system, container

        /// What the slash menu finds it by. A C4 boundary has a kind of element's name, so its
        /// slug says which is meant.
        var slug: String {
            switch self {
            case .subnet, .zone: rawValue
            case .enterprise, .system, .container: "\(rawValue)-boundary"
            }
        }
    }

    /// Tab on a decision adds a branch with its edge label open ("Yes", then "No").
    public var branches = false
    /// Tab on a participant adds a message; Tab, ↩, ⌥↩, ↑ and ↓ on a selected message.
    public var messages = false
    /// An edge into a new or inserted node takes its kind's protocol, and editing an edge
    /// label suggests protocols (artboard 22).
    public var protocols = false
    /// The Levels and rule-checks panel and the level breadcrumb (artboard 20).
    public var levels = false
    /// The card with the rule a flow breaks and its fixes.
    public var ruleCard = false
    /// STRIDE (artboard 21): the format panel's tab, the suggestion card and accepting it,
    /// the guide's ideas, and the threat table, which hides the rule card while it's open.
    public var stride = false
    /// Tab on a member of a box (a class's attribute or method, an entity's column) adds the
    /// next member, so a member never gets members of its own (OPN-138).
    public var members = false
    /// A relationship is one of the type's edge kinds (a class diagram's association,
    /// inheritance …): Connect mode draws the first, and its label editor offers them all;
    /// committing a kind's name, or its Mermaid arrow, sets it (OPN-138). The entity
    /// relationship diagram names this chrome too: its kinds are its cardinalities, typed as
    /// Mermaid's `||--o{` (OPN-139).
    public var relationshipKinds = false
    /// A relationship is a transition (OPN-140): Tab on a state adds the next one, with its
    /// transition's label open and then its name, and Connect mode draws the type's edge kind.
    /// Whatever its label says is a label, unless `relationshipKinds` is on too: then a kind's
    /// name typed there sets the kind (a network's links, OPN-142).
    public var transitions = false
    /// Connect mode offers the topic it starts from, for a transition to itself (OPN-371).
    public var loops = false
    /// The boundaries the slash menu offers: each wraps the selected topics in a boundary with
    /// that meaning and opens its title (`/subnet`, OPN-142; `/system-boundary`, OPN-141).
    public var boundaryKinds: [BoundaryKind] = []
    public var recentDetail: RecentDetail?

    /// A type that names none.
    public static let none = DiagramChrome()

    /// The chrome by name. Its keys are `DiagramKit.chromeIDs`.
    public static let providers: [String: DiagramChrome] = [
        "flow": DiagramChrome(branches: true),
        "sequence": DiagramChrome(messages: true),
        "architecture": DiagramChrome(protocols: true),
        "dataFlow": DiagramChrome(levels: true, ruleCard: true, recentDetail: .dataFlowCanvases),
        "threatModel": DiagramChrome(ruleCard: true, stride: true, recentDetail: .openThreats),
        "classDiagram": DiagramChrome(members: true, relationshipKinds: true),
        "transitions": DiagramChrome(transitions: true, loops: true),
        "links": DiagramChrome(relationshipKinds: true, transitions: true, boundaryKinds: [.subnet, .zone]),
        "systems": DiagramChrome(
            relationshipKinds: true, transitions: true, boundaryKinds: [.enterprise, .system, .container]),
    ]

    /// The chrome a type names, else none.
    public static func of(_ type: DiagramType) -> DiagramChrome {
        DiagramDescriptor[type].chrome.flatMap { providers[$0] } ?? .none
    }
}

extension CanvasController {
    /// The chrome of the canvas's type.
    public var diagramChrome: DiagramChrome { DiagramChrome.of(canvas.type) }
}
