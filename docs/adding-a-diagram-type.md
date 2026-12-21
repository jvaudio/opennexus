# Adding a diagram type

This guide walks through building a diagram type on the type kit, step by step. The worked
example is the UML class diagram (`classDiagram`, OPN-138, PR #71). It was the first type
built on the kit rather than moved onto it.

Everything here was checked against `next/0.6` at `0e666ea`. Where the kit still needs an
edit outside the type's package, the step says so and the edit is listed under
[Where the kit still needs hand edits](#where-the-kit-still-needs-hand-edits).

Background, if you want the reasons behind the format:
[`plans/0.6-type-kit.md`](plans/0.6-type-kit.md) (the format and loader),
[`plans/0.6-uml-class.md`](plans/0.6-uml-class.md) (the class diagram's own plan) and
[`plans/0.6-kit-derived-pins.md`](plans/0.6-kit-derived-pins.md) (the inventory).

## Data first, code by id

A type is a folder of JSON. Anything the format can say goes in the folder. Anything it
can't say is Swift, registered under an id, and the package names that id. No code anywhere
switches on the type's own id. The class diagram added no `case .classDiagram` and no
`if type == …`.

| What the type needs | Data in the package | Code, named by id |
| --- | --- | --- |
| Names, tint, aliases, root text, order | `type.json` | |
| Node kinds, their shapes and styles | `nodeKinds` | |
| How untyped topics get a kind | `inference.byText`, `otherwise`, `root` | `inference.provider` (`flow`, `participants`, `classes`) |
| How flows draw | `edgeKinds` | `drawing` with `drawingDrawsFlows: true` |
| Decorations on typed nodes (captions, kickers, boxes) | | `drawing` |
| Panels, cards and keys that are this type's feature | | `chrome` |
| Home and recents card drawing | | `thumbnail` |
| Refused connections | `connections` | `rules.provider` (only `dfd`) for richer checks |
| Key hints, colour mode, Convert tile, Home card | `hints`, `colorMode`, `convert`, `home` | |
| Starters and a guide | `starters/*.json`, `guide.json` | |
| Mermaid export | `export.mermaid` names a flavour | each flavour is code in `MermaidFormat` |

If your type can be built from the right-hand column's existing ids, it needs no Swift at
all, apart from the edits listed at the end. The class diagram needed new code for four
ids: the `classes` inference provider, and the `classDiagram` drawing, chrome and thumbnail.
It also needed one new format key, `compartments`.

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

The class diagram ships only `type.json`. Its starters are OPN-143 and it has no guide yet.
For a type with both, see `Types/flowchart/` or `Types/dfd/`.

### `type.json`

The manifest is described by [`schema/diagram-type.schema.json`](../schema/diagram-type.schema.json)
and read by `DiagramTypePackage` (`Sources/NexusCore/DiagramTypePackage.swift`). These are
the class diagram's identity and naming keys:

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
  order. Take the next number after the last type's: the class diagram is 17, so the next
  type is 18.
- **`technical: true`** gives the type node kinds, flows and Connect mode. Hierarchy types
  (mind map, org chart, tree, …) leave it out.
- **`layout.structure`** picks a layout engine as `family.variant`. A graph layout gives
  `direction`, `rankGap` and `nodeGap` together. The loader checks only the pattern, so use a
  structure a built-in already uses: `graph.right` (architecture, DFD, threat model, class
  diagram), `flow.down`, `swimlane.rows`, `sequence.lifelines`, or one of the hierarchy
  structures.
- **`convert`** puts the type in Convert (⌥⌘T). The `featured` tiles 1–8 are all taken, so
  a new type takes the next `more` tile. The class diagram took `more` 8. `words` are what
  the assistant converts by ("turn this into a class diagram"), in lower case. `wordOrder`
  is the type's turn among those words; take one no type uses (the class diagram took 12).
- **`home`** gives the type a card among Home's New cards. The class diagram has none:
  new types are reached through the starter picker, which lists every type (a proposed
  decision in `plans/0.6-uml-class.md`).

`DiagramKit.place` refuses a package whose Convert tile, `wordOrder` or Home card another
type holds, and names the holder.

### How a package is checked

`DiagramKit.load(folder:)` (`Sources/NexusCore/DiagramKit.swift`) checks a package in two
steps:

1. **Shape**, in `DiagramTypePackage.init`: missing or mistyped fields, an unknown key (a
   typo), a file it names that isn't there, a starter of another type, a newer `format`.
   The first problem is thrown with its path, for example
   `type.json.nodeKinds[0].look: “blob” isn’t a look`.
2. **Fit**, in `DiagramKit.problems(_:)`: required parts, and parts that agree with each
   other. For example: kinds named by inference, connections, rules, guide steps and
   compartments are the type's own; ids named by `drawing`, `chrome`, `thumbnail`,
   `inference.provider` and `colorMode` exist. Every problem is listed.

Both throw a `DiagramKitError` naming the package. `load` also refuses a package of more
than 256 files, with a file over 1 MB, or over 8 MB in all.

### Canonical JSON

Every package file must match its schema and be canonical JSON: keys sorted, two-space
indent, a trailing newline (`CanonicalJSON` in `Sources/NexusFormat/CanonicalJSON.swift`).
`DiagramKitPackageTests.packagesMatchThePublishedSchemas` checks both.

There is no script that writes package files. This Python command writes the same bytes
for all 122 package files on `next/0.6`. Here it is run on the class type's manifest:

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
summary, kind names, edge kind names, hint labels, refusal reasons, the colour mode row's
label, and the starters' and guide's text. Add the missing keys with:

```bash
NEXUS_WRITE_CATALOG=1 swift test --filter writeStringCatalog
```

Since OPN-330 this only inserts missing keys and leaves every other line as it is.
`LocalizationTests` and `DiagramKitPackageTests.hintsNameCommandsAndWordsAreLocalisable`
fail on any key that's missing.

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
`DiagramKit.inferenceProviders` and to the schema's `inference.provider` enum.
`ArchitectureSequencePackageTests` pins the set of provider ids, so update it as well.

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
| `association` | straight, solid | none, arrow |
| `inheritance` | straight, solid | none, triangle |
| `realization` | straight, dashed | none, triangle |
| `dependency` | straight, dashed | none, arrow |
| `aggregation` | straight, solid | diamond, none |
| `composition` | straight, solid | filled-diamond, none |

Each kind also has a `width` and a `labelStyle`. The optional `name` (added by OPN-138) is
for lists that show the kinds. With the `classDiagram` chrome's `relationshipKinds`, the
label editor that opens after Connect mode lists the names, and committing a name or its
Mermaid arrow sets the kind.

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
  sequence's ⌥↩ "return message". That is why the architecture and sequence types are still
  an arm of `selectHints` in `Overlays.swift`.

A hint only describes a key; it doesn't change what the key does. The class diagram's
"Tab on a member adds the next member" is the `classDiagram` chrome's `members` flag
(`DiagramChrome` in `Sources/NexusCanvas/DiagramChrome.swift`).

## 4. Colour mode (OPN-321)

`colorMode` names how a theme colours the type by default: `branch`, `type` or `risk`
(`DiagramKit.colorModes`). The class diagram says `"colorMode": "type"`.

- `Theme.colorMode(for:)` returns the theme's own mode for the type, or else the package's.
- `DiagramDescriptor.builtInColorModes` is the table built-in themes store. It is built
  from the packages, so a new type's mode is in it with no edit.
- `colorModeRow` (`label`, `modes`) gives the type a row in the theme editor. Types with
  the same label share a row (the DFD and architecture both use "DFD · Architecture"). The
  row must offer the type's `colorMode`. The class diagram has no row, so the theme editor
  doesn't show it.

Be aware: on `next/0.6` the only code that reads a theme's colour modes is the theme
editor (`ThemeSheets.swift`). Nothing on the canvas draws from it yet, so `colorMode`
changes what the theme stores, not how the canvas looks.

Hand edit: `PackageColorModeTests.storedModes` is a literal of every type's stored mode. A
type that names a `colorMode` must be added to it, as the class diagram was.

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
  (OPN-327). With a `rules.provider` that reports refusals itself (`DiagramRuleProvider.refusalCheck`;
  only `dfd` does), the generic check leaves the type to that provider, so nothing is
  flagged twice.
- **The reason is shown only by the rule card**, which is the `dataFlow` and `threatModel`
  chrome's (`DiagramChrome.ruleCard`). On other types, the class diagram included, the
  flow is flagged but its reason is on the scene, not on screen. Only the rule card offers
  Ignore, and the severity is always error.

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

Reuse an existing drawing if one fits. A new drawing is Swift: add it to
`SceneBuilder.drawings`, to `DiagramKit.drawingIDs` and to the schema's `drawing` enum. A
test holds the first two lists together.

Shapes behind or between topics are `SceneDecor` cases (`Sources/NexusScene/Scene/Scene.swift`),
drawn by `DecorRenderer`. The class diagram added `SceneDecor.compartments`, the class box
with its dividers. That needed `DecorRenderer` work for the canvas, and `SVGExporter` work
for the box's gradient and shadow in SVG.

Two more parts are code named by id:

- **`chrome`**: the type's panels, cards and keys, `DiagramChrome.providers`
  (`Sources/NexusCanvas/DiagramChrome.swift`). The class diagram's is
  `DiagramChrome(members: true, relationshipKinds: true)`. A new flag is read wherever the
  behaviour lives (`CanvasController`'s key handling, the label editor); the canvas asks
  `diagramChrome`, never the type. Register new chrome in `DiagramKit.chromeIDs` and the
  schema's `chrome` enum.
- **`thumbnail`**: the line drawing on the type's cards, a `case` in `TypeGlyph`
  (`Sources/NexusCanvas/HomeView.swift`). Register it in `TypeGlyph.drawings`,
  `DiagramKit.thumbnailIDs` and the schema's `thumbnail` enum. Without one, the card draws a
  mind map's hub.

## 8. Mermaid: Copy as Mermaid and Export (OPN-299)

`export.mermaid` names the Mermaid flavour that suits the type: `mindmap`, `flowchart`,
`sequence` or `class` (`MermaidFormat.Flavour`, `DiagramKit.mermaidFlavours`). Every type
must name one. The class diagram says `"export": { "mermaid": "class" }`.

`MermaidFormat.flavour(for:)` reads it, and every Mermaid path goes through it:

- **Export › Mermaid** and the export sheet's preview use the type's flavour, unless
  Settings › Export › "Mermaid / PlantUML flavour" (default "Auto from type") or the last
  export chose another.
- **Copy as Mermaid** (`CanvasController.copyMermaid`) writes what Export would:
  `exportText(ExportState.remembered(.mermaid, prefs:))`. Since OPN-299, Copy and Export
  share one function and can't drift apart.

`CopyMermaidTests.copyMatchesExport` runs once for each built-in package with
`export.mermaid`, so a new type is covered without a new test.

How a flavour writes the type is code. `MermaidFormat.classDiagram` hands a type with
`compartments` to `MermaidClass.export` (`Sources/NexusInterchange/MermaidClass.swift`).
That writes classes with their members, the kinds as annotations (`<<interface>>`) and each
relationship kind's arrow (`--|>`, `..|>`, `*--`, …). Mermaid `classDiagram` text imports as
the type `MermaidClass.type` finds: the first type with compartments and the `class` flavour.

A type that needs a flavour Mermaid has but the exporter doesn't (an ER diagram's
`erDiagram`, say) is code: a `MermaidFormat.Flavour` case and its writer,
`DiagramKit.mermaidFlavours`, the schema's `export.mermaid` enum, and an importer if it
should read back.

PlantUML (`PlantUMLFormat.export`) follows the same flavour, but writes only sequences,
flowcharts and mind maps. A class diagram exports to PlantUML as a mind map.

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

Every type also gets a Blank starter, with no file. That is the only starter the class
diagram has until OPN-143.

- **Ids** must be unique across every type's starters. `order` places the starter on the
  shelf: take numbers after the last starter's (100 on `next/0.6`).
- **Content rules** for new starters (`StarterContentTests.problems`): a `collection`, no
  `shelf` (Home's 25 stay as they are), two or more lower-case aliases, a root `note` that
  says how to use it, a kicker in capitals, a summary of six words or fewer with no full
  stop, 12–40 topics of six words or fewer with no repeats, only the type's own kinds, and
  no placeholder text. Two exceptions are written into the test:
  - In a sequence starter, each `relationships` entry (a message) counts towards the 12–40
    as well as each outline row.
  - An Architecture starter may also use the flowchart's and the threat model's kinds,
    because the check accepts any kind `DiagramCatalog.info` resolves for Architecture.
    Every other type gets only its own package's kinds.
- **Three or more per type.** `StarterContentTests.everyTypeAndCollectionIsStocked` wants
  at least three templates for every type. A type with fewer needs an exemption by name in
  `StarterContentTests.stocked` (`stockedLater`, which holds `classDiagram` today).
- **A guide** is `guide.json` (`schema/guide.schema.json`), named by `guide`. Its steps may
  name only the type's kinds, and a `rules` step only the type's rule provider.

Run `scripts/update-kit-inventory.sh` and the catalog writer after adding starters.

## 10. When a type fails to load (OPN-297)

A built-in package that fails its checks is left out, and its `DiagramKitError` is kept in
`DiagramKit.builtInErrors`. Each problem is logged (`os.Logger`, subsystem
`com.opennexus.core`, category `DiagramKit`).

- **In a debug build** `DiagramKit.report` stops on an assertion naming every error, so
  you see a broken package the first time anything reads a descriptor.
- **In the tests** `DiagramKitTests.builtInsLoadWithEveryRequiredPart` requires
  `builtInErrors` to be empty, and prints them when it isn't. This is the quickest way to
  read the loader's messages:

  ```bash
  swift test --filter DiagramKitTests
  ```

- **In a release build** the type isn't in any list, and `DiagramKit.failure(_:)` returns
  its error. A document with a canvas of that type opens read-only, never drawn as another
  type. `DocumentStore.readOnlyMessage` names the type, `ReadOnlyNoticeView` shows it over
  the canvas, every edit is turned away and nothing is saved. A missing folder counts as a
  failure too ("its package is missing").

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
Mermaid (`CopyMermaidTests`), the inventory pins, starter content rules, and the drawing,
chrome and thumbnail registries. They run once you add the package.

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
  checks that a provider returns only the kinds it lists.
- **A render** of a small diagram, drawn offscreen (`CanvasHarness.renderOffscreen`), for
  the pull request. The class diagram's keyboard test writes it to the path in
  `OPENNEXUS_CLASS_RENDER`, else to a temporary file; the copy in the repository is
  `docs/plans/images/0.6-uml-class.png`.

Run the whole suite before you open the pull request (`swift test`), and the iOS build
(`scripts/build-ios.sh`). The type is read on the iPad too.

## Checklist

1. `Sources/NexusCore/Types/<id>/type.json`, canonical, with the next `order`, a free
   Convert `more` tile and `wordOrder`, and `export.mermaid`.
2. Node kinds with styles; edge kinds, or `drawingDrawsFlows: true` with a flow drawing,
   or a lifeline layout.
3. `hints`, `colorMode` (and `colorModeRow` if it should be in the theme editor),
   `connections`.
4. Starters (three or more) and a guide, or an exemption in `StarterContentTests`.
5. New code only where no existing id fits, each registered in its code dictionary,
   `DiagramKit`'s list and the schema's enum.
6. The id in `DiagramKit.builtInIDs`.
7. `NEXUS_WRITE_CATALOG=1 swift test --filter writeStringCatalog`.
8. `scripts/update-kit-inventory.sh`.
9. The hand-written test literals below, where they apply.
10. The type's own tests (step 11), `swift test`, `scripts/build-ios.sh`.

## Where the kit still needs hand edits

These are the places a new built-in type still needs an edit outside its package on
`next/0.6`. Each was checked against the code or the class diagram's pull request.

| Edit | When | What fails without it |
| --- | --- | --- |
| `DiagramKit.builtInIDs` (`Sources/NexusCore/DiagramKit.swift`) | every built-in type | `UnloadedTypeTests.theBuiltInIDsAreTheShippedFolders`; in a release, a failed load would open as a mind map |
| `PackageColorModeTests.storedModes` | the type names a `colorMode` | `PackageColorModeTests.builtInColorModesAreUnchanged` |
| `KitChromeTests.placedErd` (the `testErd` fixture holds Convert `more` 9, `wordOrder` 20 and Home card 8) | the type takes one of those places | `KitChromeTests`; #71 moved the fixture from `more` 8 to 9 |
| `StarterContentTests.stocked` (`stockedLater`) | the type has fewer than three starters | `StarterContentTests.everyTypeAndCollectionIsStocked` |
| `ArchitectureSequencePackageTests` (the set of inference provider ids) | the type adds an inference provider | that test |
| Drawing, chrome, thumbnail, inference provider and Mermaid flavour registries: the code dictionary, `DiagramKit`'s list and the schema enum, each by hand | the type adds code under a new id | the tests that hold the lists together, and the loader |

The "Adding a type" table in [`plans/0.6-type-kit.md`](plans/0.6-type-kit.md) lists three
files (package, inventory, catalog). That holds for a type added with `withTypes`, which is
what `KitInventoryTests` checks. A shipped built-in also needs `builtInIDs`, and the rows
above that apply to it.

The kit's limits, which aren't edits but which a new type runs into:

- **Colour mode** reaches the theme's table and editor, but nothing on the canvas draws
  from it yet.
- **Hints** apply only in Select mode, and only to keys with a command.
- **Refusals** show their reason only through the `dataFlow` and `threatModel` rule card.
  A connection *to* a kind under a top-level topic can't be refused without flagging tree
  edges.
- **Mermaid** mapping is code. `MermaidClass` names the class diagram's kind ids
  (`interface`, `abstract`, `enum`) and edge kind ids in Swift, and `MermaidClass.type`
  takes the first type with compartments and the `class` flavour, so a second such type
  wouldn't import as itself. PlantUML has no class export.
- **`layout.structure`** is checked only as `family.variant`, not against the layout
  engines.
- **Package files** have no writer; canonical form is checked by a test.
