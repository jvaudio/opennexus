# Adding a diagram type

This guide walks through building a diagram type on the type kit, step by step. The worked
example is the UML class diagram (`classDiagram`, OPN-138, PR #71). It was the first type
built on the kit rather than moved onto it. The entity relationship diagram (`erDiagram`,
OPN-139, PR #82) came next, and shows what a second type can reuse.

Everything here was checked against `next/0.6` at `fd82f490` and the change that made the
card's drawing and the Mermaid flavours registrations (OPN-353). Where the kit still needs an
edit outside the type's package, the step says so and the edit is listed under
[Where the kit still needs hand edits](#where-the-kit-still-needs-hand-edits).

Background, if you want the reasons behind the format:
[`plans/0.6-type-kit.md`](plans/0.6-type-kit.md) (the format and loader),
[`plans/0.6-uml-class.md`](plans/0.6-uml-class.md) and
[`plans/0.6-er-diagram.md`](plans/0.6-er-diagram.md) (the two types' own plans) and
[`plans/0.6-kit-derived-pins.md`](plans/0.6-kit-derived-pins.md) (the inventory).

## Data first, code by id

A type is a folder of JSON. Anything the format can say goes in the folder. Anything it
can't say is Swift, registered under an id, and the package names that id. Don't switch on
your type's own id: the class diagram added no `case .classDiagram` and no `if type == …`.
No `switch` in `Sources/` may have a case for a type, a Mermaid flavour or a card drawing:
`TypeKitGateTests.noSwitchNamesAType` scans the sources and fails on one (D776). A few lines
still ask for the mind map, such as the one that applies the default structure to a new
document.

| What the type needs | Data in the package | Code, named by id |
| --- | --- | --- |
| Names, tint, aliases, root text, order | `type.json` | |
| Node kinds, their shapes and styles | `nodeKinds` | |
| How untyped topics get a kind | `inference.byText`, `otherwise`, `root` | `inference.provider` (`flow`, `participants`, `classes`, `entities`, `systems`) |
| How flows draw | `edgeKinds` | `drawing` with `drawingDrawsFlows: true` |
| Decorations on typed nodes (captions, kickers, boxes) | | `drawing` |
| Panels, cards and keys that are this type's feature | | `chrome` |
| Home and recents card drawing | `thumbnailLines`, or `thumbnail` to borrow a built-in type's | |
| Refused connections | `connections` | `rules.provider` (only `dfd`) for richer checks |
| Key hints, colour mode, Convert tile, Home card | `hints`, `colorMode`, `convert`, `home` | |
| Starters and a guide | `starters/*.json`, `guide.json` | |
| Mermaid export | `export.mermaid` names a flavour | each flavour is code beside its exporter, registered in `MermaidFormat.Flavour.allCases` |

If your type can be built from the right-hand column's existing ids, it needs no Swift at
all, apart from the edits listed at the end. The class diagram needed new code for three
ids: the `classes` inference provider, and the `classDiagram` drawing and chrome.
It also needed one new format key, `compartments`. The ER diagram needed two: the
`entities` provider and the `er` Mermaid flavour. It names the class diagram's chrome, and no
drawing. The state machine needed two: the `transitions` chrome and the `state` flavour.
The network diagram needed two: the `links` chrome and the `network` flavour. It names the architecture's drawing for its icons.
The C4 diagram needed three: the `systems` provider, the `systems` chrome and the `c4` flavour.

## 1. The package and its manifest

### The folder

A built-in type is a folder under `Sources/NexusCore/Types/`, named after the type's id:

```
Sources/NexusCore/Types/classDiagram/
  type.json              the manifest
  guide.json             optional: its guide
  starters/<id>.json     optional: its starters
```

`Package.swift` copies the whole `Types` folder into NexusCore's resource bundle
(`.target(name: "NexusCore", resources: [.copy("Types")])`), so you don't need to add a new
folder to the package. Every module and extension links NexusCore, so the type is readable
everywhere: the Mac app, the iPad app, Quick Look, the `nexus` tool and the MCP server.

The class, ER, state machine, network and C4 diagrams have starters (OPN-143) and no guide
yet. For a type with both, see `Types/flowchart/` or `Types/dfd/`.

### `type.json`

The manifest is described by
[`schema/diagram-type.schema.json`](../schema/diagram-type.schema.json) and read by
`DiagramTypePackage` (`Sources/NexusCore/DiagramTypePackage.swift`). These are the class
diagram's identity and naming keys:

```json
{
  "format": 1,
  "id": "classDiagram",
  "version": "1.0.0",
  "order": 17,
  "name": "Class Diagram",
  "summary": "Classes with their attributes and methods, and how they relate",
  "category": "software",
  "aliases": ["class diagram", "uml class", "classes", "object model"],
  "tint": "#1E8BE0",
  "root": { "isTitle": true, "text": "Classes" },
  "topicText": { "main": "Class", "sub": "attribute" },
  "technical": true,
  "layout": { "direction": "right", "nodeGap": 48, "rankGap": 120, "structure": "graph.right" },
  "convert": { "order": 8, "tile": "more", "wordOrder": 12, "words": ["class diagram", "uml class"] }
}
```

(The excerpt is laid out for reading. The real file is canonical: see
[Canonical JSON](#canonical-json) below.)

- **`id`** is what `.nexus` files write as the canvas's type (`DiagramType.rawValue`): a
  letter, then letters and digits. A new type doesn't need a Swift constant;
  `DiagramType(rawValue: "classDiagram")` works anywhere.
- **`format`** is `1`, the format this build reads (`DiagramTypePackage.formatVersion`). A
  package for a newer format is refused before anything else in it is read.
- **`version`** is the package's own `major.minor.patch`.
- **`order`** is the type's place in every list of types. It must not repeat another type's
  order. Take the next number after the last type's: the C4 diagram is 21, so the next
  type is 22.
- **`technical: true`** gives the type node kinds, and draws its tree edges as flows.
  Hierarchy types (mind map, org chart, tree, …) leave it out. Connect mode doesn't depend
  on it: every type has it.
- **`layout.structure`** picks a layout engine as `family.variant`. A graph layout gives
  `direction`, `rankGap` and `nodeGap` together. The loader checks only the pattern, so use a
  structure a built-in already uses: `graph.right` (architecture, DFD, threat model, class,
  ER and state diagrams), `flow.down` (flowchart, network and C4 diagrams), `swimlane.rows`, `sequence.lifelines`, or one of the hierarchy
  structures.
- **`convert`** puts the type in Convert (⌥⌘T). The `featured` tiles 1–8 are all taken, so
  a new type takes the next `more` tile. The class diagram took `more` 8, the ER diagram 9
  the state machine 10, the network diagram 11 and the C4 diagram 12, so the next is 13. `words` are what the assistant converts by ("turn this into a class
  diagram"), in lower case. `wordOrder` is the type's turn among those words; take one no
  type uses (1–16 are taken, so the next is 17).
- **`home`** gives the type a card among Home's New cards. The class diagram has none:
  new types are reached through the starter picker, which lists every type (a proposed
  decision in `plans/0.6-uml-class.md`).

`DiagramKit.place` refuses a package whose Convert tile, `wordOrder` or Home card another
type holds, and names the holder.

### Keys the class diagram doesn't use

| Key | What it does | Used by |
| --- | --- | --- |
| `asksForNodeTypes` | converting to the type asks the person to confirm the first-level topics' kinds. Needs `technical` and an `inference` to suggest them | architecture, DFD, threat model |
| `inference.imported` | the kind a Mermaid flowchart import gives a node whose shape names none (`A[x]`). Without it the node stays untyped and is inferred | flowchart (`process`) |
| `lanes` | the lanes a new canvas starts with (`id`, `title`). A type with lanes lays its steps out in them | swimlane |
| `layout.byStructure` | the direction and gaps for another structure of the same family. The type's own structure isn't allowed here | swimlane (`swimlane.columns`) |
| `relationships` | how relationships draw on a technical type: `pillLabel` is what a pill label draws as (`plain` by default), and `routedLine` the line that elbow and curved ones take instead. `router` and `feedback` are under [Routed lines](#routed-lines) | architecture (`boxed`), flowchart (`flow-vh`) |
| `threats` | its canvases list STRIDE threats: risk badges, and CSV export as a threat table | threat model |
| `trustMarksRisk` | a trust boundary draws red and implies medium trust | threat model |
| `export.plantuml` | the PlantUML element a node declares as when its kind names none (`rectangle` by default). Read only for the `flowchart` flavour | architecture (`component`) |

Three optional keys on a node kind:

- **`icon`**: the icon the kind draws, where the `drawing` draws one (`architecture`, and
  `sequence` for kinds whose `look` is `icon`).
- **`protocol`**: the label an edge into the kind gets by default. Only the `architecture`
  chrome applies and suggests it.
- **`stride`**: the STRIDE categories that apply to the kind, as letters (`["S", "R"]`).
  Only the `threatModel` chrome's STRIDE tab shows them.

### How a package is checked

`DiagramKit.load(folder:)` (`Sources/NexusCore/DiagramKit.swift`) checks a package in two
steps:

1. **Shape**, in `DiagramTypePackage.init`: missing or mistyped fields, an unknown key (a
   typo), a file it names that isn't there, a newer `format`.
   The first problem is thrown with its path, for example
   `type.json.nodeKinds[0].look: “blob” isn’t a look`.
2. **Fit**, in `DiagramKit.problems(_:)`: required parts, and parts that agree with each
   other. For example: kinds named by inference, connections, rules, guide steps and
   compartments are the type's own; ids named by `drawing`, `chrome`, `thumbnail`,
   `inference.provider` and `colorMode` exist. Every problem is listed.

Some ids need more of the package. An inference provider needs every kind it returns.
`dfd` rules need the kinds `process` and `store`. The `dataFlow` chrome needs `dfd` rules,
and the `threatModel` chrome needs `threats: true`.

The app's own packages are checked in two goes (OPN-323, D746). Finding the types
(`DiagramKit.loadAll`) reads each `type.json` and guide, and no starter: a process that lists no
starters, such as Quick Look's, never pays for them. The starters are read and checked the first
time `DiagramTypePackage.starters` is asked for. A bad one is then left out and logged, and stops a
debug build. `StarterStoreTests.everyBuiltInReadsWhole` reads every built-in with
`load(folder:)`, limits included, and asks for its `checkedStarters`, which throws what is wrong
with one, so a bad starter fails the tests before it ships.

`load(folder:)`, for a package from elsewhere, reads the starters with the rest. A bad one is left
out there too, the type and its other starters stay, and the first call to `starters` logs it
without stopping anything (D894). `decode(manifest:files:source:)` refuses the whole package for it.

Both throw a `DiagramKitError` naming the package. `load` also refuses a package of more
than 256 files, with a file over 1 MB, or over 8 MB in all.

### Canonical JSON

Every package file must match its schema and be canonical JSON: keys sorted, two-space
indent, a trailing newline (`CanonicalJSON` in `Sources/NexusFormat/CanonicalJSON.swift`).
`DiagramKitPackageTests.packagesMatchThePublishedSchemas` checks both.

There is no script that writes package files. This Python command writes the same bytes
for all 123 package files on `next/0.6`. Here it is run on the class type's manifest:

```bash
python3 -c 'import json,sys; n=lambda s: (lambda x: int(x) if x.is_integer() and abs(x)<2**53 else x)(float(s)); p=sys.argv[1]; d=json.load(open(p),parse_float=n); open(p,"w").write(json.dumps(d,indent=2,sort_keys=True,ensure_ascii=False)+"\n")' Sources/NexusCore/Types/classDiagram/type.json
```

For your own type, replace `classDiagram` with your type's id. Run it once for each file you
write: `type.json`, `guide.json` and each starter.

The `parse_float` part follows `CanonicalJSON`'s number rule: a whole number is written
without a decimal point, so an edge width of `1.0` becomes `1` and `2.50` becomes `2.5`.
Plain `json.dumps` would leave `1.0`, and the package test would reject the file.

The test is the authority. If the command and the test disagree, the test wins.

### Hand edit: register the id as a built-in

Add the id to `DiagramKit.builtInIDs` in `Sources/NexusCore/DiagramKit.swift`. The class
diagram's line is:

```swift
DiagramType(rawValue: "classDiagram"),  // OPN-138: a package with no code-era case
```

This list is how the app tells "a type we ship that failed to load" from "a type from a
newer file" (step 10). `UnloadedTypeTests.theBuiltInIDsAreTheShippedFolders` fails until
the list matches the folders in `Types/`.

### Strings

The interface shows the package's English text through the string catalog,
`Sources/NexusScene/Resources/Localizable.xcstrings`. This includes the type's name and
summary, kind names and captions, edge kind names, hint labels, refusal reasons, the colour mode row's
label, the starters' names, summaries and kickers, and the guide's steps. Add the missing keys
with:

```bash
NEXUS_WRITE_CATALOG=1 swift test --filter writeStringCatalog
```

Since OPN-330 this only inserts missing keys and leaves every other line as it is.
`LocalizationTests` and `DiagramKitPackageTests.hintsNameCommandsAndWordsAreLocalisable`
fail on any key that's missing.

An importer's report lines ("State diagram statement") are interface text too. Write them as
`CoreText.t("…")`, or `CoreText.f("… %@", x)` with a value in them, as `StateDiagramReport` and
`MermaidClass` do. The scan reads `Sources/NexusInterchange`, so a line written that way must be
in the catalog; it doesn't see a plain `report.skip("…")`, which would stay English.

Not in the catalog, because they aren't interface text: the root's and new topics' text
("Entities", "string name") and an imported `[*]`'s ("Start", "End"), which are written into the
document; and a kind's `category`, which only the icon library's own kinds show.

## 2. Node kinds and edge kinds

### Node kinds

`nodeKinds` lists what a topic on the type can be. Each kind gives an `id`, `name`,
`caption`, `slug`, `shape`, `look`, `category`, and a `style`: the full style layer the
kind adds, as `TopicStyle` keys. Here is the class diagram's `class` kind and one of its
members (the second style shortened):

```json
{
  "id": "class", "name": "Class", "caption": "CLASS", "slug": "class",
  "category": "Class", "look": "step", "shape": "rectangle",
  "style": {
    "border": "solid", "borderColor": "ink", "borderWidth": 1.5, "cornerRadius": 4,
    "fill": "solid", "fillColor": "canvas", "fontWeight": "semibold",
    "shadow": "none", "shape": "rectangle", "textColor": "ink"
  }
},
{
  "id": "attribute", "name": "Attribute", "caption": "ATTRIBUTE", "slug": "attribute",
  "category": "Member", "look": "step", "shape": "rectangle",
  "style": { "align": "left", "border": "none", "fill": "none", "fontSize": 13 }
}
```

The kinds appear in the format panel's Type picker and the slash menu (`/interface` makes
a topic an interface). The scene styles each topic by its kind.

**Which kind an untyped topic gets.** Choose one of two ways:

- **Words**, as data: `inference.byText` (a kind and the words that suggest it; the first
  match wins), plus `otherwise` and `root`.
- **Code**, by id: `inference.provider`. The class diagram uses `classes`
  (`DiagramInferenceProvider.classes` in `Sources/NexusCore/Diagram.swift`). Words can't say
  "under a class" or "has a parenthesis": a child of the root is a class, and so is a
  floating topic (one with no parent). A topic under a class is a method if its text has a
  `(`, otherwise an attribute. A provider lists every kind it returns (`kinds`), and the
  loader refuses a package that lacks any of them.

A new provider is Swift: a `static let` on `DiagramInferenceProvider`, added to
`DiagramKit.inferenceProviders` and, in the same order, to the schema's `inference.provider`
enum. Two tests need a hand edit:

- `ArchitectureSequencePackageTests` pins the set of provider ids.
- `KitKindCheckTests.everyInferenceProviderReturnsExactlyItsKinds` fails if the provider
  returns a kind it doesn't list, and also if it lists one it never returns over the test's
  sample canvases. If no sample gets one of your kinds, add a text that does to
  `KitKindCheckTests.texts`. The ER diagram added `int id PK`, for its primary keys.

The provider is NexusCore code, which must also build against FoundationEssentials alone.
Run `scripts/build-essentials.sh`; CI does.

**Compartments.** `"compartments": ["attribute", "method"]` (added by OPN-138) draws those
kinds inside the top-level topic they're under, one compartment per kind, in that order.
Only a technical type laid out as a graph may have them. The scene and layout read
`DiagramDescriptor.compartments`, never the type's id.

### Edge kinds

`edgeKinds` lists how flows draw. The first one draws the type's tree edges. A
relationship whose `kind` is another edge kind's id draws with that kind's look. The class
diagram has six:

| id | `line`, `dash` | `ends` (from, to) |
| --- | --- | --- |
| `association` | elbow, solid | none, arrow |
| `inheritance` | elbow, solid | none, triangle |
| `realization` | elbow, dashed | none, triangle |
| `dependency` | elbow, dashed | none, arrow |
| `aggregation` | elbow, solid | diamond, none |
| `composition` | elbow, solid | filled-diamond, none |

Each kind also has a `width` and a `labelStyle`. The optional `name` (added by OPN-138) is
for lists that show the kinds. With the `classDiagram` chrome's `relationshipKinds`, Connect
mode draws the first kind, the label editor that opens after it lists the names, and
committing a name sets the kind. Committing Mermaid's notation works too, but that is code
(`CanvasController.relationshipKind`): it knows the class diagram's arrows, by edge kind id,
and the ER diagram's cardinalities (`||--o{`), by the kinds' `ends`.

The `links` chrome (the network diagram's) has both: Tab adds the next device and its link, and a
kind's name typed as the link's label sets its kind. `/subnet` and `/zone` wrap the selection in a
boundary with that meaning (`DiagramChrome.boundaryKinds`). Its kinds have `none` at both ends, which is also what tells the
draw.io export to write the lines as links and every boundary (`DiagramDescriptor.drawsLinks`).

The `systems` chrome (the C4 diagram's) is the same with boundaries of its own: `/enterprise-boundary`,
`/system-boundary` and `/container-boundary`, which the format panel offers in place of the network
and trust meanings.

With the `transitions` chrome (the state machine's), Connect mode draws the first kind too, and
also offers the state it starts from, last, for a transition to itself. Its label is always a label: nothing typed there names a kind. Tab on a state adds the
next state and the transition to it, label first. With either chrome the format panel's
"Technical type" menu lists the type's kinds.

`dash` is optional too. Leave it out when solid or dashed means something apart from the
kind, as on the ER diagram, whose sixteen kinds are cardinalities and whose dash says whether
the relationship is identifying. With that chrome, Connect mode draws such a kind solid.
Changing the kind by name keeps the dash, and so does Reset Style.

### Routed lines

`"relationships": {"router": "ranks"}` (OPN-204, D778) draws the type's lines round its topics:
right-angled, each on its own track, through the strips between the graph's ranks, which widen
when they need to (up to six times `rankGap`). The class, ER, state and C4 diagrams have it. It is
the only key a type needs, on a technical type laid out as a graph.

- It routes tree edges and relationships whose line is `elbow` or `flow-*`. A relationship that
  nobody gave a style is an elbow on such a type, not a curve (D865). Give your edge kinds
  `"line": "elbow"` too: a `straight`, `curved` or `zigzag` line is one the person chose, and is
  drawn that way, unrouted.
- `"feedback": "loop"` makes a line against the flow leave ahead and come round to enter from
  behind, for a type where the direction is an order, like the state machine. Without it (or with
  `"direct"`) the line goes straight back.
- `"ports": "rows"`, on a type with `compartments`, ends a line at the row it is tied to: a
  relationship whose end is a column's topic meets the entity's edge at that column's middle
  (D780). Nothing else says which row: it is the relationship's own `from` or `to`. Lines tied to
  the box are spread along its side and give way to rows, which never move. Two rows of one box
  are drawn as the box's loop.
- A line with an end on a zone, boundary or summary isn't routed, nor is one from a topic to
  itself, which draws as a loop (D779).
- Lines meet a topic at its shape's outline, whatever the shape: a diamond's slope, a pill's end.
- Labels need nothing from you. The gap between ranks widens for them, and each is placed on its
  own line clear of topics, other labels and caps (OPN-146). Where the flow runs right that also
  keeps nearly all of them off other lines; where it runs down, about one in ten can still lie
  over one.

Write the names in `DiagramKit.routerIDs`, `feedbackIDs` and `portIDs`; `Tests/kit-inventory.json`
lists the types that have a router, and so does `RouteSceneTests.onlyATypeWithARouterIsRouted`, by
hand.

### A technical type with no edge kinds (OPN-327)

A technical type must say how its flows draw. Without `edgeKinds` it loads only in one of
these cases:

- **Its drawing draws them.** Give `"drawingDrawsFlows": true` and a `drawing` from
  `DiagramKit.flowDrawingIDs` (`architecture`, `flowchart`, `swimlane`, `threatModel`). The
  flowchart does this, because its decision branches leave sideways, and one edge kind can't
  say that:

  ```json
  "drawing": "flowchart",
  "drawingDrawsFlows": true,
  ```

- **It is laid out as lifelines** (`sequence.lifelines`). It draws no tree edges, and its
  messages are relationships.

Naming a flow drawing alone isn't enough. The loader refuses it with "a technical type
needs an edge kind for its flows". `drawingDrawsFlows` with edge kinds is refused too,
because the first edge kind would draw the flows and the drawing's flow code would never
run. `KitKindCheckTests` covers each case. The class diagram has its own drawing, which is
not a flow drawing, and six edge kinds, so the key doesn't apply to it.

## 3. Key hints (OPN-326)

`hints` words the hint bar at the bottom of the canvas (`CanvasStatusBar`,
`Sources/NexusCanvas/Overlays.swift`) for the type:

```json
"hints": [
  { "command": "topic.addChild", "label": "add a member" },
  { "command": "topic.addSiblingAfter", "label": "next class or member" },
  { "command": "element.connect", "label": "relationship, then its kind" }
]
```

`command` is a command id from `CommandRegistry`. The bar draws that command's key in the
person's key profile (here Tab, ↩ and ⇧⌘L), then `Loc.t(label)`.
`DiagramKitPackageTests.hintsNameCommandsAndWordsAreLocalisable` checks that each command
exists and each label is in the catalog.

Limits:

- Hints word only the Select mode bar, before its undo and "hold ⌘" hints. Edit and
  Connect modes keep the bar every type has.
- A hint must name a command. A key with no command can't be a package hint, such as the
  sequence's ⌥↩ "return message". That keeps the sequence's hints in `selectHints`
  (`Overlays.swift`), under the `messages` chrome flag.

A hint only describes a key; it doesn't change what the key does. The class diagram's
"Tab on a member adds the next member" is the `classDiagram` chrome's `members` flag
(`DiagramChrome` in `Sources/NexusCanvas/DiagramChrome.swift`). The ER diagram names the same
chrome, so Tab on a column adds the next column.

## 4. Colour mode (OPN-321)

`colorMode` names how a theme colours the type by default: `branch`, `type` or `risk`
(`DiagramKit.colorModes`). The class diagram says `"colorMode": "type"`.

- `Theme.colorMode(for:)` returns the theme's own mode for the type, or else the package's.
- `DiagramDescriptor.builtInColorModes` is the table built-in themes store. It is built
  from the packages, so a new type's mode is in it with no edit.
- `colorModeRow` (`label`, `modes`) gives the type a row in the theme editor. Types with
  the same label share a row (the DFD and architecture both use "DFD · Architecture"). The
  row must offer the type's `colorMode`. The class and ER diagrams have no row, so the theme
  editor doesn't show them.

Be aware: on `next/0.6` the only code that reads a theme's colour modes is the theme
editor (`ThemeSheets.swift`). Nothing on the canvas draws from it yet, so `colorMode`
changes what the theme stores, not how the canvas looks.

`PackageColorModeTests.storedModes` reads the inventory (step 6), so it needs no edit.

## 5. Refused connections (OPN-320)

`connections` says which flows between kinds aren't allowed. The first entry that covers a
pair decides. A pair no entry covers is allowed. A missing `from` or `to` covers every kind.
A refused entry needs a `why`:

```json
"connections": [
  { "allowed": false, "from": "attribute", "why": "Relationships join classes, not their members." },
  { "allowed": false, "from": "method", "why": "Relationships join classes, not their members." }
]
```

`ConnectionRules.check` (`Sources/NexusCore/ConnectionRules.swift`) flags every flow the
table refuses, on any type, with no code of the type's own. The scene draws the flow red
and dashed, with the "!" chip, and keeps the reason on `Scene.refusals`. A canvas can
ignore one refusal: `diagram.ignoredRules` holds `refused:<flow id>`.

Things to know before you write the table:

- **Tree edges are flows too.** The class diagram refuses flows *from* a member, but it
  can't refuse flows *to* one: every class-to-member tree edge would be flagged.
- **Rules change what is seen.** With `rules.kinds`, only flows between those kinds are
  checked, and the loader refuses a refused connection that names a kind outside them
  (OPN-327). With a `rules.provider` that reports refusals itself
  (`DiagramRuleProvider.refusalCheck`; only `dfd` does), the generic check leaves the type to
  that provider, so nothing is flagged twice.
- **The reason is said as the flow is drawn**, in a toast, when Connect mode or the `transitions`
  chrome's Tab draws one the table refuses (`CanvasController.sayRefusal`). The flow is still
  added. After that it is only flagged. The rule card, with its Ignore and fixes, is the
  `dataFlow` and `threatModel` chrome's (`DiagramChrome.ruleCard`). The severity is always error.

## 6. Pinned counts: the inventory (OPN-330)

The tests that pin what the kit holds read one checked-in file, `Tests/kit-inventory.json`.
It lists the types, template starters, guides, Convert "more" tiles, Home cards, colour mode
rows and colour modes. After adding a type, starter, tile, card or colour mode, run:

```bash
scripts/update-kit-inventory.sh
```

It runs `KitInventoryTests/writeKitInventory`, adds what's new and writes nothing if an
entry the file lists is gone or has moved. Use `--remove` when you mean to drop one. For the
class diagram it added `classDiagram` to `types`, `convertMore` and `colorModes`.

The tests that read the file include
`DiagramKitTests.builtInsLoadWithEveryRequiredPart`,
`KitInventoryTests.theBuiltInsAreTheInventory`, `StarterGalleryTests`, `StarterLibraryTests`,
`StarterContentTests`, `TemplateTests`, `GuideTests`, `KitChromeTests` and `KitLookupTests`.
Don't edit their numbers by hand; regenerate the file.

`KitInventoryTests.aSeventeenthTypeChangesOnlyTheDocumentedFiles` adds a code-free type from
`Tests/KitFixture/fixtureOutline` and checks that the package folder, the inventory and the
catalog are the only files it needs. That test runs the type inside `DiagramKit.withTypes`,
so it doesn't cover the edits a shipped built-in still needs
([below](#where-the-kit-still-needs-hand-edits)).

## 7. Drawing

The scene draws a technical type from its package: kinds, styles, edge kinds, layout. What
data can't say goes in a **drawing**, named by `drawing` and looked up in
`SceneBuilder.drawings` (`Sources/NexusScene/Scene/TechDrawing.swift`):

```swift
"classDiagram": TechDrawing(decor: SceneBuilder.classDiagramDecor, flow: nil),
```

- `decor` returns a `TechDecor` for each typed node: its caption and where it sits, a
  kicker, numbers, icons, badges. `classDiagramDecor` puts «interface», «abstract» or
  «enumeration» over the class name.
- `flow`, for types with `drawingDrawsFlows`, draws a tree edge as a flow.

Reuse an existing drawing if one fits, or name none, as the ER diagram does. A new drawing is
Swift: add it to `SceneBuilder.drawings`, to `DiagramKit.drawingIDs` and to the schema's
`drawing` enum, in the same order as `drawingIDs`. `KitLookupTests.namedCodeMatchesItsLists`
holds all three together. A drawing with a `flow` also goes in `DiagramKit.flowDrawingIDs`
and in the schema's `drawingDrawsFlows` rule
(`FlowPackageTests.onlyAFlowDrawingStandsInForAnEdgeKind`, which also spells out the loader's
message with those names in it).

Drawing code is part of the scene builder, which must build without CoreText: name fonts as
`SceneFont` and measure through `TextEngine`
([`plans/0.6-scene-text-engine.md`](plans/0.6-scene-text-engine.md)). Run
`scripts/build-scene-portable.sh`; CI does.

Shapes behind or between topics are `SceneDecor` cases (`Sources/NexusScene/Scene/Scene.swift`),
drawn by `DecorRenderer`. The class diagram added `SceneDecor.compartments`, the class box
with its dividers. That needed `DecorRenderer` work for the canvas, and `SVGExporter` work
for the box's gradient and shadow in SVG.

One more part is code named by id, and one is data:

- **`chrome`**: the type's panels, cards and keys, `DiagramChrome.providers`
  (`Sources/NexusCanvas/DiagramChrome.swift`). An id names a behaviour, not a type:
  `classDiagram` is `DiagramChrome(members: true, relationshipKinds: true)`, and the class and
  ER diagrams both name it. Reuse an id whose flags are what you need. New chrome must differ
  from every existing one, or `KitChromeTests.namedInterfaceHasCodeBehindIt` fails. A new flag
  is read wherever the behaviour lives (`CanvasController`'s key handling, the label editor);
  the canvas asks `diagramChrome`, never the type. Register new chrome in
  `DiagramKit.chromeIDs` and, in the same order, the schema's `chrome` enum.
- **`thumbnailLines`**: the line drawing on the type's cards, one stroke a line. All numbers are
  from 0 to 1: `x` and widths are fractions of the card's width, `y` and heights of its height.

  ```json
  "thumbnailLines": [
    "box 0 0.16 0.36 0.64",
    "line 0.36 0.56 0.64 0.56",
    "box 0.64 0.16 0.36 0.64"
  ]
  ```

  | Stroke | Draws |
  | --- | --- |
  | `line x y x y …` | from each point to the next |
  | `loop x y x y x y …` | the same, closed |
  | `box x y width height [corner]` | a rectangle; the corner's radius is a fraction of the height |
  | `ellipse x y width height` | an ellipse in that box |
  | `circle x top diameter [right]` | a circle centred on `x`, or `right` of it; `diameter` and `right` are fractions of the height |
  | `curve x y`, then `x y x y` … | a quadratic: a control point and an end each |
  | `cubic x y`, then `x y x y x y` … | a cubic: two control points and an end each |

  It is registered nowhere else. `ThumbnailLineTests.everyTypeDrawsItsOwn` wants one from every
  built-in type, unlike any other's. A pack may give `thumbnail` instead, the name of a drawing
  a built-in lends (`DiagramKit.thumbnailIDs`). With neither, the card draws a mind map's hub.

## 8. Mermaid: Copy as Mermaid and Export (OPN-299)

`export.mermaid` names the Mermaid flavour that suits the type: `mindmap`, `flowchart`,
`sequence`, `class`, `er`, `state`, `network` or `c4` (`MermaidFormat.Flavour`, `DiagramKit.mermaidFlavours`). Every type
must name one. The class diagram says `"export": { "mermaid": "class" }`, the ER diagram
`"er"`. Settings › Export and the export sheet list every registered flavour by themselves.

`MermaidFormat.flavour(for:)` reads it, and every Mermaid path goes through it:

- **Export › Mermaid** and the export sheet's preview use the type's flavour, unless
  Settings › Export › "Mermaid / PlantUML flavour" (default "Auto from type") or the last
  export chose another.
- **Copy as Mermaid** (`CanvasController.copyMermaid`) writes what Export would:
  `exportText(ExportState.remembered(.mermaid, prefs:))`. Since OPN-299, Copy and Export
  share one function and can't drift apart.

`CopyMermaidTests.copyMatchesExport` runs once for each built-in package with
`export.mermaid`, so a new type is covered without a new test.

How a flavour writes the type is code, registered as a `MermaidFormat.Flavour`
(`Sources/NexusInterchange/MermaidFlavour.swift`). `MermaidFormat.classDiagram` hands a type with
`compartments` to `MermaidClass.export` (`Sources/NexusInterchange/MermaidClass.swift`).
That writes classes with their members, the kinds as annotations (`<<interface>>`) and each
relationship kind's arrow (`--|>`, `..|>`, `*--`, …). Mermaid `classDiagram` text imports as
the type `MermaidClass.type` finds: the first type with compartments and the `class` flavour.
`MermaidER` (`MermaidER.swift`, beside it) does the same for the ER diagram and `er`.

`MermaidState` does it for the state machine and `state` (`stateDiagram-v2`).

`MermaidNetwork` does it for the network diagram and `network`, which is a Mermaid flowchart: two
flavours open the same header. Such a flavour also gives `claims`, which looks at the lines after
the header for a mark its exporter writes (`classDef openNexusNetwork`). A flavour that claims the
text is asked first; without the mark it is `flowchart`'s.

`MermaidFlow` writes every type whose package says `flowchart`, and `MermaidFlowReader` reads both
flavours' text, so a label in quotes or a subgraph means the same in either.

`MermaidC4` does it for the C4 diagram and `c4` (`C4Context`, `C4Container`, `C4Component`; which one
follows from the kinds on the canvas). Where Mermaid has an argument each for what the model keeps as
one text, the flavour splits it: an element's name, `[technology]` and description are its lines. What
Mermaid reads but can't draw it writes as a comment of ours (`Flavour.note`), which only that flavour
gets to read. `MermaidOutline` is the nesting it shares with `MermaidNetwork`.

A type that needs a flavour Mermaid has but the exporter doesn't (`requirementDiagram`, say) is
code. The ER diagram's `er` is the example to copy:

1. A new file, `Sources/NexusInterchange/Mermaid<Name>.swift`, with the writer, the reader and
   the registration, which says which first line opens it, in a file (`opens`) and pasted (`headers`):

   ```swift
   extension MermaidFormat.Flavour {
       public static let er = MermaidFormat.Flavour(
           "er", headers: ["erDiagram"], opens: { $0.hasPrefix("erdiagram") }, write: { MermaidER.export($0) },
           read: { MermaidER.parse($0, title: $1, report: &$2) })
   }
   ```

   A reader returns nil when its type isn't loaded, and the text is refused as unsupported. If
   the flavour's diagrams have names, it says which words they may be with a `MermaidNames` of
   its own (`MermaidER.rule`).
2. Its entry in `MermaidFormat.Flavour.allCases` (`MermaidFlavour.swift`).
3. Its name in `DiagramKit.mermaidFlavours` and the schema's `export.mermaid` enum, in the same
   order. `TypeKitGateTests.theFlavourListsAgree` holds the three lists together.

Nothing else lists flavours: the exporter, the importer, pasting, the export sheet and Settings
read `allCases`. Pasted text is Mermaid when its first line is one of
a flavour's `headers`, exactly as Mermaid spells them, and nothing more. A flavour whose header is a word
ordinary text begins with asks for its direction too (`needsDirection`, `graph LR`).

PlantUML (`PlantUMLFormat.export`) follows the type's flavour: a flavour may register a
`plantUML` writer. Only `sequence`, `flowchart`, `network` and `c4` do. Class, ER and state diagrams export to
PlantUML as mind maps.

## 9. Starters

A starter is a ready-made document of the type, in `starters/<id>.json`, described by
`schema/starter.schema.json` and listed in the manifest's `starters`. Here is a flowchart
starter, `Types/flowchart/starters/apiFlow.json`, shortened:

```json
{
  "id": "apiFlow",
  "type": "flowchart",
  "name": "API request flow",
  "title": "API request flow",
  "summary": "Client → gateway → services",
  "kicker": "FLOW",
  "category": "software",
  "collection": "engineering",
  "aliases": ["api", "request", "flow"],
  "order": 2,
  "outline": [
    "Client request >start",
    "  Gateway authenticates",
    "    Token valid? >decision",
    "      Route to service",
    "      Return 401 >end"
  ]
}
```

The outline is indented two spaces a level. `>kind` gives a topic a node kind.

Every type also gets a Blank starter, with no file.

On a type with edge kinds, give each entry of `relationships` a `kind`: the id of one of them.
It is then drawn as Connect mode draws that kind, with its caps, dash and width (OPN-143). Without
one it is a plain line. A boundary's `meaning` may be `group`, `zone`, `vpc`, `subnet`, `trust`,
`enterprise`, `system` or `container`.

- **Ids** must be unique across every type's starters, and the file is named after the id.
  `order` places the starter on the shelf. Orders run from 1 without a gap, so take the
  numbers straight after the last starter's (115 on `next/0.6`): 116, 117, 118.
- **Content rules** for new starters (`StarterContentTests.problems`): a `collection`, no
  `shelf` (Home's 25 stay as they are), two or more lower-case aliases, a root `note` that
  says how to use it, a kicker in capitals, a summary of six words or fewer with no full stop,
  12–40 topics of six words or fewer, a root topic that isn't the type's
  placeholder, only the type's own kinds, no placeholder text, and no real company, product or
  person (the test's `realNames`). `details`, `boundaries` and `lanes` name topics that are in
  the outline, and so do `relationships` (`StarterLibraryTests`). A text that one of these
  names is in the outline once, since it is found by its text. No other text repeats either, but
  for rows: a column or a member is unique in its box, and two boxes may have the same one (D895).
  Two exceptions are written into the test:
  - In a sequence starter, each `relationships` entry (a message) counts towards the 12–40
    as well as each outline row.
  - An Architecture starter may also use the flowchart's and the threat model's kinds,
    because the check accepts any kind `DiagramCatalog.info` resolves for Architecture.
    Every other type gets only its own package's kinds.
- **The laid-out starter** is checked too, by other tests in that file: no two topics
  overlap; on a technical type every topic but a title root has a kind, given or inferred; if
  the type has a guide, the starter meets its required steps; and it breaks no data flow rule.
- **A golden image each.** `StarterContentTests.everyStarterMatchesItsGolden` compares every
  template with `Tests/NexusCanvasTests/StarterGoldens/<id>.png`, and fails for a starter
  with no file. Draw the new ones, look at them, and commit them:

  ```bash
  REGENERATE_GOLDENS=1 swift test --filter everyStarterMatchesItsGolden
  ```

  This rewrites every starter's image, so commit only the new files and restore the others
  (`git restore Tests/NexusCanvasTests/StarterGoldens` leaves untracked files alone).
- **Three or more per type.** `StarterContentTests.everyTypeAndCollectionIsStocked` wants
  at least three templates for every type, with no exemptions since OPN-143.
- **Clear lines and labels.** `TypeStarterTests` holds the starters of the types it lists to what
  a person should open: no line through a topic or on another line, no label over a topic, a
  label, a cap or a line, no line across a boundary it has no end in or over a boundary's title,
  and Mermaid text that reads back as the same diagram. Add a new type to its `types`. The order
  of the outline decides the order in each rank, so moving a line there usually fixes a crossing.
- **A guide** is `guide.json` (`schema/guide.schema.json`), named by `guide`. Its steps may
  name only the type's kinds, and a `rules` step only the type's rule provider. A tip's
  `{command.id}` must be a real command, and the Blank starter must not already meet the
  first step (`GuideTests`).

After adding starters or a guide, run `scripts/update-kit-inventory.sh` and the catalog
writer, and draw the goldens.

## 10. When a type fails to load (OPN-297)

A built-in package that fails its checks is left out, and its `DiagramKitError` is kept in
`DiagramKit.builtInErrors`. Each problem is logged (`os.Logger`, subsystem
`com.opennexus.core`, category `DiagramKit`).

- **In a debug build** `DiagramKit.report` stops on an assertion naming every error, so
  you see a broken package the first time anything reads a descriptor.
- **In the tests**, which are a debug build, that assertion stops the test process as soon as
  a test reads the types. `DiagramKitTests.builtInsLoadWithEveryRequiredPart` requires
  `builtInErrors` to be empty, but the process stops before it can say so. Read the loader's
  messages in the crash output, after "Fatal error". This is the shortest run that shows them:

  ```bash
  swift test --filter DiagramKitTests
  ```

- **In a release build** the type isn't in any list, and `DiagramKit.failure(_:)` returns
  its error. A document with a canvas of that type opens read-only, never drawn as another
  type. `DocumentStore.readOnlyMessage` names the type, `ReadOnlyNoticeView` shows it over
  the canvas, every edit is turned away and nothing is saved. A missing folder counts as a
  failure too ("its package is missing").

A bad starter is not a bad type (OPN-323, D894): the type loads, and the starter is left out when the
starters are first read. A debug build, and so the tests, stops on it as above.

This works only for ids in `DiagramKit.builtInIDs` (step 1). A type id the build doesn't
list is treated as a type from a newer file and opens as an editable mind map (D6).

To test what a broken package does without breaking the build's own, use
`DiagramKit.withFailures(errors) { … }`. Inside it, the calling task sees those types as
failed. `UnloadedTypeTests` and `UnloadedTypeDocumentTests` show how: copy a real package
to a temporary folder, damage its manifest and read it with `DiagramKit.loadAll`. To try a
package without installing it, use `DiagramKit.withTypes([package]) { … }`, which adds it
beside the built-ins for that task only. The fixtures in `Tests/NexusCanvasTests/KitFixtures/`
(`testErd`, `testCrew`, `testRiskMap`) and `Tests/KitFixture/` are loaded that way.

## 11. The tests a new type adds

Many tests cover a new type without new code, because they loop over every built-in
package: schema and canonical form (`DiagramKitPackageTests`), hints and strings, Copy as
Mermaid (`CopyMermaidTests`), the inventory pins, starter content rules and goldens, and the
drawing and chrome registries, its card's drawing and the scan for switches. They run once you add the package.

What a new type brings, modelled on the class diagram's
`Tests/NexusCanvasTests/ClassDiagramTests.swift` and
`Tests/NexusInterchangeTests/MermaidClassTests.swift`:

- **The type answers as its package says.** Its default structure, display name, root
  text, default topic text by depth, and whether it is technical, asks for node types and
  has a title root (`ClassDiagramTests.theTypeAnswersAsItsPackageSays`).
- **Built with keys only.** Drive the canvas through `CanvasHarness`
  (`Tests/NexusCanvasTests/Harness.swift`), which sends real key events into the canvas
  view and its editor. Build a small diagram with Tab, Return, `/` and Connect mode, then
  check kinds, relationships and their looks
  (`ClassDiagramTests.buildsAClassDiagramWithKeysOnly`). CI has no Automation permission
  for XCUITest (OPN-44), so this is how the keyboard flow is tested.
- **Round trip.** Export that diagram in the type's flavour, import it back, compare the
  two models, and export again to the same text (`ClassDiagramTests.roundTripsThroughMermaid`).
- **Import of hand-written text,** if the type has its own importer: samples, and what is
  approximated or reported as not kept (`MermaidClassTests`).
- **Each code id you added.** Behaviour tests for new chrome flags, decor, drawing and
  inference. `KitKindCheckTests.everyInferenceProviderReturnsExactlyItsKinds` already
  checks a provider's list against what it returns, both ways (step 2).
- **A render** of a small diagram, drawn offscreen (`CanvasHarness.renderOffscreen`), for
  the pull request. The class diagram's keyboard test writes it to the path in
  `OPENNEXUS_CLASS_RENDER`, else to a temporary file; the copy in the repository is
  `docs/plans/images/0.6-uml-class.png`.

Before you open the pull request, run what CI runs:

```bash
scripts/lint.sh                   # Swift formatting, and what shared modules may import
swift test
scripts/build-essentials.sh       # NexusCore without Foundation, if you added code there
scripts/build-scene-portable.sh   # the scene builder without CoreText, if you added a drawing
scripts/build-ios.sh              # the type is read on the iPad too
```

CI runs all five whether or not you added code. The first run of `build-essentials.sh`
fetches and builds swift-foundation, which takes a few minutes.

## Checklist

1. `Sources/NexusCore/Types/<id>/type.json`, canonical, with the next `order`, a free
   Convert `more` tile and `wordOrder`, `export.mermaid` and `thumbnailLines`.
2. Node kinds with styles; edge kinds, or `drawingDrawsFlows: true` with a flow drawing,
   or a lifeline layout.
3. `hints`, `colorMode` (and `colorModeRow` if it should be in the theme editor),
   `connections`.
4. Starters (three or more), the type in `TypeStarterTests.types`, and a guide if it has one.
   `REGENERATE_GOLDENS=1 swift test --filter everyStarterMatchesItsGolden`, committing only
   the new images.
5. New code only where no existing id fits, each registered in its code dictionary,
   `DiagramKit`'s list and the schema's enum, in the same order.
6. The id in `DiagramKit.builtInIDs`.
7. `NEXUS_WRITE_CATALOG=1 swift test --filter writeStringCatalog`.
8. `scripts/update-kit-inventory.sh`.
9. The hand-written test literals below, where they apply.
10. The type's own tests (step 11), then `scripts/lint.sh`, `swift test`,
    `scripts/build-essentials.sh`, `scripts/build-scene-portable.sh` and
    `scripts/build-ios.sh`.

## Where the kit still needs hand edits

### Every new built-in type

These files, and no others, whatever the type is:

| File | What changes |
| --- | --- |
| `Sources/NexusCore/Types/<id>/` | the package: `type.json`, and its starters and guide |
| `Sources/NexusCore/DiagramKit.swift` | the id in `builtInIDs`. Without it `UnloadedTypeTests.theBuiltInIDsAreTheShippedFolders` fails, and in a release a failed load would open as a mind map |
| `Sources/NexusScene/Resources/Localizable.xcstrings` | its strings, by the catalog writer |
| `Tests/kit-inventory.json` | its entries, by `scripts/update-kit-inventory.sh` |
| `Tests/NexusCanvasTests/StarterGoldens/<id>.png` | an image for each starter, drawn by the command in step 9 |
| `Tests/NexusCanvasTests/<Name>Tests.swift` | the type's own tests (step 11) |

### Only when it applies

| Edit | When | What fails without it |
| --- | --- | --- |
| The type's id in `RouteSceneTests.onlyATypeWithARouterIsRouted` | the type names a router | that test |
| A new inference provider: `DiagramInferenceProvider` (`Diagram.swift`), `DiagramKit.inferenceProviders`, the schema's `inference.provider` enum, the set in `ArchitectureSequencePackageTests`, and `KitKindCheckTests.texts` if no sample gets one of its kinds | no provider or `byText` fits | the loader, `KitLookupTests.namedCodeMatchesItsLists`, `ArchitectureSequencePackageTests.inferenceProvidersReturnOnlyTheirKinds`, `KitKindCheckTests.everyInferenceProviderReturnsExactlyItsKinds` |
| A new drawing: `SceneBuilder.drawings` (`TechDrawing.swift`), `DiagramKit.drawingIDs` (and `flowDrawingIDs`), the schema's `drawing` enum (and its `drawingDrawsFlows` rule) | no drawing fits | the loader, `KitLookupTests.namedCodeMatchesItsLists`, `FlowPackageTests.onlyAFlowDrawingStandsInForAnEdgeKind` |
| New chrome: `DiagramChrome.providers` and a flag where the behaviour lives, `DiagramKit.chromeIDs`, the schema's `chrome` enum | no chrome fits | the loader, `KitChromeTests.namedInterfaceMatchesItsLists` |
| A new Mermaid flavour: `Mermaid<Name>.swift`, `MermaidFormat.Flavour.allCases`, `DiagramKit.mermaidFlavours`, the schema's `export.mermaid` enum | no flavour fits | the loader, `TypeKitGateTests.theFlavourListsAgree` |

Each of those is an entry in a list. None is a `case` in a `switch`:
`TypeKitGateTests.noSwitchNamesAType` fails on one.

The "Adding a type" table in [`plans/0.6-type-kit.md`](plans/0.6-type-kit.md) lists three
files (package, inventory, catalog). That holds for a type added with `withTypes`, which is
what `KitInventoryTests` checks.

The kit's limits, which aren't edits but which a new type runs into:

- **Colour mode** reaches the theme's table and editor, but nothing on the canvas draws
  from it yet.
- **Hints** apply only in Select mode, and only to keys with a command.
- **Refusals** say their reason once, as the flow is drawn. A connection *to* a kind under a
  top-level topic can't be refused without flagging tree edges.
- **Mermaid** mapping is code. `MermaidClass` names the class diagram's kind ids
  (`interface`, `abstract`, `enum`) and edge kind ids in Swift, and `MermaidClass.type`
  takes the first type with compartments and the `class` flavour, so a second such type
  wouldn't import as itself. `MermaidER.type` and `MermaidState.type` do the same with `er` and
  `state`. PlantUML has no class, ER or state export. Pasted text is recognised as Mermaid by the
  registered flavours' `headers`, so a new one needs no edit there.
- **`layout.structure`** is checked only as `family.variant`, not against the layout
  engines.
- **Package files** have no writer; canonical form is checked by a test.
