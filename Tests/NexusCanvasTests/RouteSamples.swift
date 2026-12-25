import Foundation
import NexusCore

/// A class, an entity relationship and a state diagram for the tests of routed lines: those
/// types have no starters until OPN-143. Each has a line past a rank, lines against the flow,
/// several into one box, and labels.
enum RouteSamples {
    static let classType: DiagramType = "classDiagram"
    static let erType: DiagramType = "erDiagram"
    static let stateType: DiagramType = "stateDiagram"

    static var all: [(name: String, canvas: Canvas)] {
        [("classDiagram", classDiagram()), ("erDiagram", erDiagram()), ("stateDiagram", stateDiagram())]
    }

    /// Boxes with their members, then lines: from, to, the type's edge kind, a label.
    static func build(
        _ title: String, _ type: DiagramType, _ boxes: [(String, [String])],
        _ lines: [(String, String, String, String)],
        then: (inout CanvasEditor, [String: NodeID]) -> Void = { _, _ in }
    ) -> Canvas {
        var c = Canvas(id: "c1", title: title, type: type, rootText: title)
        var undo = UndoStack()
        let kinds = DiagramDescriptor[type].kit?.edgeKinds ?? []
        try! c.edit("Sample", undo: &undo) { e in
            var ids: [String: NodeID] = [:]
            for (name, members) in boxes {
                let id = try e.addChild(of: e.canvas.root, text: name)
                ids[name] = id
                for m in members { ids["\(name).\(m)"] = try e.addChild(of: id, text: m) }
            }
            for (from, to, kind, label) in lines {
                let r = e.connect(ids[from]!, to: ids[to]!, label: label)
                e.updateRelationship(r) {
                    $0.kind = kind
                    kinds.first { $0.id == kind }!.apply(to: &$0)
                }
            }
            then(&e, ids)
        }
        return c
    }

    /// `boxes` classes in a random tree of associations, with more between any two of them,
    /// `lines` in all, every one with a label. Seeded. Of another type its boxes are that type's,
    /// each with `rows` rows, and its lines are of the kinds named. `onRows`, each line goes from
    /// its box's first row to one of the others' rows, as a foreign key's does.
    static func large(
        boxes: Int, lines: Int, _ type: DiagramType = classType, tree: String = "association",
        more: String = "dependency", rows: Int = 0, onRows: Bool = false
    ) -> Canvas {
        var state: UInt64 = 204
        func random(_ n: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(n))
        }
        var links: [(String, String, String, String)] = []
        for i in 1..<boxes { links.append(("Class \(random(i))", "Class \(i)", tree, "")) }
        while links.count < lines {
            let (a, b) = (random(boxes), random(boxes))
            if a != b { links.append(("Class \(a)", "Class \(b)", more, "")) }
        }
        for i in links.indices { links[i].3 = "uses \(i)" }
        let members = (0..<rows).map { "int column_\($0)" }
        if onRows {
            for i in links.indices {
                links[i].0 += ".\(members[0])"
                links[i].1 += ".\(members[1 + random(rows - 1)])"
            }
        }
        return build("Large", type, (0..<boxes).map { ("Class \($0)", members) }, links)
    }

    static func classDiagram() -> Canvas {
        build(
            "Lending library", classType,
            [
                ("Library", ["+ name: String", "+ open()"]), ("Catalogue", ["+ search(text): Item"]),
                ("Item", ["+ title: String", "+ year: int", "+ isLoaned(): bool"]), ("Book", ["+ isbn: String"]),
                ("Film", ["+ minutes: int"]), ("Member", ["+ name: String", "+ borrow(item)"]),
                ("Loan", ["+ due: Date", "+ renew()"]), ("Reminder", ["+ send()"]),
            ],
            [
                ("Library", "Catalogue", "composition", ""), ("Catalogue", "Item", "aggregation", "lists"),
                ("Item", "Book", "association", ""), ("Book", "Item", "inheritance", ""),
                ("Film", "Item", "inheritance", ""), ("Library", "Member", "aggregation", "members"),
                ("Member", "Loan", "association", "holds"), ("Loan", "Item", "association", "of"),
                ("Reminder", "Loan", "dependency", ""), ("Library", "Reminder", "association", "sends"),
            ])
    }

    static func erDiagram() -> Canvas {
        build(
            "Orders", erType,
            [
                ("CUSTOMER", ["int id PK", "string name", "string email"]),
                ("ORDER", ["int id PK", "int customer_id FK", "date placed"]),
                ("LINE_ITEM", ["int order_id FK", "int product_id FK", "int quantity"]),
                ("PRODUCT", ["int id PK", "string title"]), ("ADDRESS", ["int id PK", "string city"]),
                ("SUPPLIER", ["int id PK"]),
            ],
            [
                ("CUSTOMER", "ORDER", "exactlyOneToZeroOrMore", "places"),
                ("ORDER", "LINE_ITEM", "exactlyOneToOneOrMore", "contains"),
                ("PRODUCT", "LINE_ITEM", "exactlyOneToZeroOrMore", "in"),
                ("CUSTOMER", "ADDRESS", "exactlyOneToZeroOrMore", "has"),
                ("ADDRESS", "ORDER", "zeroOrOneToZeroOrMore", "ships to"),
                ("CUSTOMER", "LINE_ITEM", "zeroOrOneToZeroOrMore", "returns"),
                ("SUPPLIER", "PRODUCT", "oneOrMoreToOneOrMore", "supplies"),
                ("PRODUCT", "CUSTOMER", "zeroOrMoreToZeroOrMore", "wanted by"),
            ])
    }

    /// Relationships that end on columns (D780): foreign keys to the keys they refer to, two of
    /// them to the same one, and one inside its own entity.
    static func erColumns() -> Canvas {
        build(
            "Staff", erType,
            [
                ("DEPARTMENT", ["int id PK", "string name", "int site_id FK"]),
                ("EMPLOYEE", ["int id PK", "string name", "int department_id FK", "int manager_id FK"]),
                ("SITE", ["int id PK", "string city"]), ("BADGE", ["int employee_id FK", "date issued"]),
                ("PAYSLIP", ["date month", "int employee_id FK", "int amount"]),
            ],
            [
                ("SITE.int id PK", "DEPARTMENT.int site_id FK", "exactlyOneToZeroOrMore", "houses"),
                ("DEPARTMENT.int id PK", "EMPLOYEE.int department_id FK", "exactlyOneToZeroOrMore", "employs"),
                ("EMPLOYEE.int id PK", "EMPLOYEE.int manager_id FK", "zeroOrOneToZeroOrMore", "manages"),
                ("EMPLOYEE.int id PK", "BADGE.int employee_id FK", "exactlyOneToZeroOrMore", "wears"),
                ("EMPLOYEE.int id PK", "PAYSLIP.int employee_id FK", "exactlyOneToZeroOrMore", "is paid by"),
                ("EMPLOYEE", "DEPARTMENT.string name", "zeroOrOneToZeroOrMore", "runs"),
            ])
    }

    /// A C4 container diagram: it flows down, with a line back up, a loop and a line past a rank.
    static func c4() -> Canvas {
        build(
            "Banking", "c4Diagram",
            [
                ("Customer", []), ("Web app", []), ("API", []), ("Database", []), ("Mail system", []),
                ("Mainframe", []),
            ],
            [
                ("Customer", "Web app", "relationship", "Visits"), ("Web app", "API", "relationship", "Calls [JSON]"),
                ("Customer", "API", "relationship", "Uses the mobile app"),
                ("API", "Database", "relationship", "Reads and writes"),
                ("API", "Mail system", "relationship", "Sends mail with"),
                ("API", "Mainframe", "twoWay", "Accounts"), ("Mail system", "Customer", "relationship", "Mails"),
                ("API", "API", "relationship", "retries"),
            ])
    }

    static func stateDiagram() -> Canvas {
        build(
            "Checkout", stateType,
            [
                ("start", []), ("Cart", []), ("Paying", []), ("Paid?", []), ("Packing", []), ("Shipped", []),
                ("Cancelled", []), ("end", []),
            ],
            [
                ("start", "Cart", "transition", ""), ("Cart", "Paying", "transition", "check out"),
                ("Cart", "Cart", "transition", "add item"), ("Paying", "Paid?", "transition", "submit"),
                ("Paid?", "Packing", "transition", "yes"), ("Paid?", "Cart", "transition", "no"),
                ("Packing", "Packing", "transition", "wait"), ("Packing", "Packing", "transition", "recount"),
                ("Packing", "Shipped", "transition", "collected"), ("Cart", "Cancelled", "transition", "leave"),
                ("Packing", "Cancelled", "transition", "cancel"), ("Shipped", "end", "transition", ""),
                ("Cancelled", "end", "transition", ""),
            ]
        ) { e, ids in
            e.update(ids["start"]!) { $0.nodeType = "start" }
            e.update(ids["end"]!) { $0.nodeType = "end" }
            e.update(ids["Paid?"]!) { $0.nodeType = "choice" }
        }
    }
}
