# OpenNexus and Xmind compared

**As of December 1, 2026.** This page compares OpenNexus 0.4 with Xmind as researched in
November 2026; Xmind's pages were last checked on December 1, 2026. Xmind's features, plans
and prices change often, so check [xmind.com](https://xmind.com/) for what is current.

Xmind is a trademark of its owner. OpenNexus is not affiliated with, endorsed by or
sponsored by Xmind.

## The two products

**Xmind** is a commercial mind-mapping app that has shipped since 2006. It runs on Mac,
Windows, Linux, iOS, iPadOS, Android and the web, with optional cloud sync, team spaces,
real-time co-editing and a cloud AI agent metered by credits. It has a free tier with limits;
paid plans cost US$4.92 to US$10 a month on annual billing, and Enterprise is priced by
sales. It suits people who work across platforms or in teams, and who want hosted
collaboration and cloud AI.

**OpenNexus** is a free, MIT-licensed app for mind maps and technical diagrams. Version 0.4
ships as a Mac app for macOS 27 on Apple silicon; the iPad and iPhone app is built but not
yet released. It has no accounts, keeps documents in local files, and uses only Apple's
on-device model for AI. It suits Mac users who draw technical diagrams (flowcharts, data
flows, threat models, architecture, sequence) and want open formats and local files.

Both use the same keyboard defaults for building a map: Tab adds a child topic and
Return (Enter) adds a sibling.

## Where OpenNexus is ahead

- **Technical diagram types.** Flowchart, swimlane, data flow, threat model, architecture
  and sequence canvases, which Xmind does not have.
- **Guided creation.** Guide mode for five diagram types, with steps, tips and checks.
- **Keyboard depth.** A ⌘K command palette, ⌘J quick jump, linking by keyboard, four key
  profiles and conflict detection.
- **Price and licence.** Free and open source under MIT, with no accounts and no watermark.
- **Privacy.** The Mac app has no network entitlement; network features are off until you
  turn them on.
- **File formats.** Canonical JSON with a published schema, more import formats, and export
  to diagram code (Mermaid, PlantUML, draw.io).
- **Math and presenting.** TeX with chemistry, and a presenter with three motion styles and
  video export.

## Where Xmind is ahead

- **Platforms.** Windows, Linux, Android and a full web editor; OpenNexus has a Mac app and
  a read-only web viewer.
- **iPhone and iPad.** Xmind is on the App Store; OpenNexus's iPad and iPhone app has only
  run in the simulator.
- **Maturity.** Twenty years and, by its own count, more than 100 million users, against
  four OpenNexus releases since October 2026.
- **Languages.** Xmind is in 11 languages; OpenNexus is in English only.
- **Collaboration.** Real-time co-editing with comments and @mentions, team spaces, roles
  and SSO. OpenNexus's live sessions are a Labs feature through a server you run, and it has
  no team administration.
- **AI.** Xmind's agent can search the web and use a large cloud model; OpenNexus uses only
  Apple's on-device model. Xmind also makes AI videos from Pitch.
- **Content and templates.** Link previews and embeds, and a public template gallery.

## Feature comparison

49 rows. OpenNexus is ahead in 20, Xmind in 12, they are even in 15, and two have no clear
leader. The OpenNexus column describes the code in this repository; "Built, unproven" marks
features whose milestone notes say they have not been run by hand or against live services.

### Platform and business model

| Capability | Xmind (Nov 2026) | OpenNexus 0.4 | Ahead |
| --- | --- | --- | --- |
| Mac app | Yes, with a native-style visual refresh in April 2026 | Native AppKit and SwiftUI, macOS 27, Apple silicon only | Even |
| Windows and Linux | Yes | None | Xmind |
| iPad and iPhone | Shipping on the App Store | Built in the repo ([M47b](plans/M47b.md), [M47c](plans/M47c.md)); run only in the simulator, not on a device; not released | Xmind |
| Android | Yes | None | Xmind |
| Web | Full editor | Read-only viewer (outline, search, present) and offline PWA | Xmind |
| Price | Free tier with limits; US$4.92 to US$10 a month for paid plans | Free, MIT licence, no accounts, no watermark | OpenNexus |
| Privacy model | Cloud on AWS; local files optional | The Mac app has no network entitlement. Updates, sharing, sync and live sessions are off until turned on and go through a separate service; shares, sync and sessions are end-to-end encrypted | OpenNexus |
| Languages | 11 | English only (strings are in a catalog, ready for translation) | Xmind |
| Maturity | 20 years, 100M+ users | Four releases since October 2026; about 970 Swift tests plus web and server tests; parts of 0.4 built, unproven | Xmind |

### Diagram types

| Capability | Xmind (Nov 2026) | OpenNexus 0.4 | Ahead |
| --- | --- | --- | --- |
| Tree structures | 9, mixed per branch | The same 9, mixed per branch, plus an alternating timeline | Even |
| Flowchart | 4 shapes on topics; free relationship lines | Typed flowchart canvas with graph layout | OpenNexus |
| Swimlane process | None | Yes | OpenNexus |
| Data flow diagram | None | Yes, with rule checks (for example, an entity can't write to a store directly) and trust boundaries | OpenNexus |
| Threat model | None | Yes, STRIDE, with a CSV threat table | OpenNexus |
| Architecture | None | Yes, with an icon set and VPC and subnet boundaries | OpenNexus |
| Sequence | None | Yes | OpenNexus |
| Whiteboard | Zones and floating topics | Whiteboard canvas type, plus zones | Even |
| UML class, ER, state, C4, BPMN, network | None | Not canvas types yet; Mermaid class diagrams are read and written | Neither |
| Convert between types | Switch structure only | Convert with a live preview; map to flowchart to data flow and back is lossless in tests | OpenNexus |

### Editing and content

| Capability | Xmind (Nov 2026) | OpenNexus 0.4 | Ahead |
| --- | --- | --- | --- |
| Keyboard creation | Tab adds a child, Return a sibling; arrows; remappable shortcuts | The same defaults; conflict detection, scopes, four key profiles, Hyper key | OpenNexus |
| Linking by keyboard | A shortcut starts a relationship; picking the target needs the mouse | Connect mode with hints and a text filter | OpenNexus |
| Command palette | None | ⌘K palette and ⌘J quick jump | OpenNexus |
| Mouse affordances | Floating toolbar, Add Topic buttons | Fold control, context menus, Add Topic buttons | Even |
| Topic elements | Markers, stickers, labels, notes, audio notes, links, attachments, numbering | The same set, plus backlinks and comment threads | Even |
| Math | Equations (LaTeX) | TeX and mhchem chemistry, drawn as vectors | OpenNexus |
| Link previews and embeds | Yes, new in 27.01 | None | Xmind |
| Themes and styling | Themes, skeletons, colour themes, theme editor, 35 shapes | 12 themes and a theme builder, 9 node styles, 24 skeletons, 32 shapes, contrast checker | Even |
| Templates | Template library and public gallery | 100 built-in starters; save and share `.nexusstarter` files | Xmind |
| Guided creation | None | Guide mode for 5 diagram types, with steps, tips and rule checks | OpenNexus |

### Views, planning and presenting

| Capability | Xmind (Nov 2026) | OpenNexus 0.4 | Ahead |
| --- | --- | --- | --- |
| Outline | Outliner, with real-time teamwork | Outline and Split views with linked selection | Even |
| Focus tools | ZEN with timer, Show Branch Only, filtering | ZEN, Focus, filter bar, navigation panel, minimap | Even |
| Tasks and Gantt | Assignees, dependencies, working-day calendars with holidays, shared calendar view | Start, due, owner, progress, priority, four dependency kinds with lag, Gantt, CSV and ICS | Even |
| Presenting | Pitch mode; export to PowerPoint | Present with three motion styles, presenter view, laser pointer; export PDF, PowerPoint (which Keynote opens) and video | OpenNexus |
| AI video | Pitch video generated by AI | None | Xmind |

### AI and agents

| Capability | Xmind (Nov 2026) | OpenNexus 0.4 | Ahead |
| --- | --- | --- | --- |
| Model | Cloud, metered: 50 credits once, or 500 to 800 a month | Apple's on-device model only; no meter, nothing leaves the device | Depends: Xmind for model power, OpenNexus for privacy and cost |
| Agent chat | Xmind Agent: reads the map, searches the web, uses files and Notion | AI panel: several chats, Discussion mode, a plan of changes to review before applying; no web search, no large model | Xmind |
| Generate and grow | Text, link or file to map; Grow Ideas; work breakdown; to-dos | Ghost suggestions, prompt bar, breakdown, sprint plan, find gaps, text to map, describe to diagram | Even |
| Diagram-aware AI | None | STRIDE threat suggestions; diagram as Mermaid code | OpenNexus |
| Image and audio in | Image to map, draw to map, record to map | Image and multi-page PDF to map (Vision), record to map; no draw to map | Even |
| Agent access | Hosted MCP (cloud maps, OAuth), ChatGPT app, CLI with Skill | Local MCP server over stdio and the `nexus` CLI, on local files; no hosted endpoint, no ChatGPT app | Even |

### Files, sharing and ecosystem

| Capability | Xmind (Nov 2026) | OpenNexus 0.4 | Ahead |
| --- | --- | --- | --- |
| Native format | `.xmind` zip of JSON | `.nexus` package of canonical JSON with a [published schema](../schema/nexus.schema.json); Git merge driver | OpenNexus |
| Import | Markdown, OPML, Word, FreeMind, MindManager and others | 15 import formats, including `.xmind` (Zen and XMind 8), Mermaid, PlantUML, draw.io, and images and PDFs | OpenNexus |
| Export | PNG, SVG, PDF, Markdown, Word, Excel, PowerPoint, OPML, TextBundle | 22 export choices, adding Mermaid, PlantUML, draw.io, `.xmind` and interactive HTML (the Keynote choice writes a `.pptx` that Keynote opens) | OpenNexus |
| Share links | Cloud share and embed links | End-to-end encrypted links to your own bucket, a gist or a server you run. Built, unproven on live services | Even |
| Sync and history | Xmind cloud; 3 to 30 days of history | Your own S3 bucket, synced folders or Git; history and conflict resolution. Built, unproven on live buckets | Even |
| Real-time co-editing | Yes, with comments and @mentions | Live sessions in Labs through a self-hosted relay; when two people type in one topic, the last commit wins | Xmind |
| Team administration | Spaces, roles, SSO on Enterprise | None, by design | Xmind |
| Integrations | Notion, web clipper, ChatGPT, connectors on the web | Obsidian plugin (read-only), Safari clipper, Shortcuts, Quick Look, Spotlight, widgets | Even |
| Extensibility | Closed | Open source; starters and guides are data files. No plugin API | OpenNexus |

## Xmind plans

Prices are per month on annual billing, from [xmind.com/pricing](https://xmind.com/pricing)
and [xmind.com/business](https://xmind.com/business).

| Plan | Price (US$) | AI credits | Limits and unlocks |
| --- | --- | --- | --- |
| Free | 0 | 50, once | 10 online maps, 3 sheets per map, 5 Pitch slides, watermark on export, PNG export only |
| Pro | 4.92 | 50, once | Unlimited Pitch, all exports, equations, attachments, topic links, no watermark; Gantt view only |
| Premium | 8.25 | 500 a month | AI features, tasks, editable Gantt, unlimited online maps and sheets, 30-day version history |
| Business | 10.00 a seat | 800 a seat a month | Team space, roles and permissions, comments and @mentions, shared calendar view |
| Enterprise | Contact sales | Custom | SAML SSO, unlimited version history, SCIM (listed as coming soon) |

OpenNexus has no plans or prices: every feature is free.

## Sources

Xmind:

- [xmind.com](https://xmind.com/) (xmind.net redirects here; xmind.ai redirects to
  [app.xmind.com](https://app.xmind.com/))
- [Pricing](https://xmind.com/pricing) and [Xmind Business](https://xmind.com/business)
- [What's new](https://xmind.com/whats-new) and [Changelog](https://xmind.com/changelog)
- [Jan 22, 2026 release](https://xmind.com/releases/26-01-zone-task-gantt) and
  [Oct 22, 2025 release](https://xmind.com/releases/25-10-project-management)
- [Xmind MCP Server](https://xmind.com/integrations/mcp) and
  [AI workflow with Xmind](https://xmind.com/blog/ai-workflow-with-xmind)
- [User guide](https://xmind.com/user-guide)
- [Releasebot: Xmind release notes](https://releasebot.io/updates/xmind) (a third-party copy
  of the desktop changelog)
- [Techlicious: Xmind's new AI helper](https://www.techlicious.com/blog/xminds-new-ai-helper-builds-your-mind-maps-with-you/)
  (published in partnership with Xmind)

OpenNexus:

- [v0.4 release notes](https://github.com/jvaudio/opennexus/releases/tag/v0.4)
- [README](../README.md), the milestone plans in [`docs/plans/`](plans) (each ends with its
  known gaps), and the source under [`Sources/`](../Sources)
