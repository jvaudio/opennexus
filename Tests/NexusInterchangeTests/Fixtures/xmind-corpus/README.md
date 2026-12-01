# Xmind import corpus (OPN-117)

`XmindCorpusTests` imports every `.xmind` file here and logs what each loses. All the files
are made for this repository and are MIT-licensed with it; none comes from a third party.

**None of them was saved by the Xmind app.** They are made to the formats as Xmind's own SDK
and XMind 8 files write them, so they show what the importer does with those shapes, not
everything a real Xmind file holds (styles Xmind writes on every topic, its theme records,
`metadata.json`, thumbnails, comments, task data and the like). Real files are checked by hand
with `XmindRealFileTests` and stay out of the repository.

## How they were made

| Files | Made with | Source and licence |
| --- | --- | --- |
| `zen-*.xmind` (content.json) | `scripts/xmind-corpus/make-corpus.cjs`, using Xmind's open-source SDK, npm `xmind` 2.2.33 (and its `xmind-model` 1.1.12) | SDK: github.com/xmindltd/xmind-sdk-js, MIT. Files: this repository, MIT |
| `xmind8-*.xmind` (content.xml) | the same script, writing XMind 8's XML by hand | This repository, MIT |

Run `cd scripts/xmind-corpus && npm ci && node make-corpus.cjs` to make them again (ids are
random, so every file changes).

## What each file covers

| File | Structures | Elements |
| --- | --- | --- |
| zen-mind-map | map.unbalanced | note, labels, priority and flag markers, web link, folded branch |
| zen-logic-chart | logic.right | relationship, boundary on two subtopics, boundary around a branch (`master`) |
| zen-brace-map | brace.right | summary |
| zen-org-chart | org-chart.down | callout |
| zen-tree-chart | tree.right | floating topic |
| zen-timeline | timeline.horizontal | |
| zen-fishbone | fishbone.leftHeaded | |
| zen-matrix | matrix, spreadsheet, spreadsheet.column (three sheets) | |
| zen-tree-table | treetable | |
| zen-structure-variants | 14 sheets: logic.left, map.clockwise, map.anticlockwise, map, map.floating, org-chart.up, tree.left, timeline.vertical, timeline.horizontal.up/.down, fishbone.rightHeaded, brace.left, logic-chart.right/.left | |
| zen-mixed-branches | a mind map whose branches are a logic chart, a fishbone and an org chart | |
| zen-notes-labels-links | map.unbalanced | plain and rich-text-only notes, labels, web, mailto, topic, file and relative links, numbering |
| zen-markers | | 44 markers from every group the SDK lists |
| zen-relationships-boundaries-summaries | logic.right | two relationships, three boundaries, a summary, a callout |
| zen-images-attachments | map.unbalanced | an image, an attachment, an image whose file is missing |
| zen-multiple-sheets-themes | three sheets | the SDK's robust, snowbrush and business themes |
| xmind8-structures | 13 sheets: every structure XMind 8 offers, with their left and up forms | |
| xmind8-topic-contents | map.unbalanced | plain and HTML notes, an HTML-only note, labels, markers, an image |
| xmind8-elements | logic.right, org-chart.down (two sheets) | summary, callout, two boundaries, attachment, file link, floating topic, a relationship to a missing topic |
| xmind8-styles-comments | map.unbalanced | styles.xml theme and topic style, sheet background, comments.xml, legend |

## Wanted: files saved by the Xmind app

Each of these lacks a sample saved by Xmind itself. Add any you can share under the MIT
licence (a short map is enough) and list it here with its Xmind version:

- Every structure from Xmind 2020 or later, and which class Xmind writes for the matrix
  (`matrix` or `spreadsheet`) and for the tree table.
- Brace map, tree table and matrix: no XMind 8 equivalent, so only generator files here.
- Zen notes as Xmind writes them now (`realHTML`, `ops`), audio notes, comments, task data.
- A theme and per-topic styles as the Xmind app writes them, with a skeleton and colour theme.
- Zones, stickers, illustrations, equations and numbering set in the app.
- Any file from XMind 8 itself (these XMind 8 files are written to its format by hand).
