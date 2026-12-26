<h1>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="brand/svg/lockup/opennexus-lockup-dark.svg">
    <img src="brand/svg/lockup/opennexus-lockup-light.svg" alt="OpenNexus" width="320">
  </picture>
</h1>

An open-source, native **macOS 27**, **iPadOS 27** and **iOS 27** app for mind maps and technical diagrams:
Xmind's keyboard flow, plus flowcharts, data flow diagrams, threat models, architecture
and sequence diagrams, and AI that runs on your Mac by default. Apple silicon only.

Choosing between OpenNexus and Xmind? [OpenNexus and Xmind compared](docs/compare-xmind.md)
shows, row by row, where each one is ahead.

The full product brief, design artboards, tokens and build plan are in [`Handoff/`](Handoff/README.md).
Milestone plans and results live in [`docs/plans/`](docs/plans), and design decisions in
[`docs/DECISIONS.md`](docs/DECISIONS.md).
Adding a diagram type? [Adding a diagram type](docs/adding-a-diagram-type.md) walks through
building one on the type kit, with the UML class diagram as the worked example.

## Layout

```
Package.swift          Swift package: all app logic, testable without the UI
Sources/
  NexusCore            graph model, reversible edits (patches), undo, tree operations, tasks
  NexusLayout          pure layout engines and branch-line geometry
  NexusFormat          .nexus package read/write, canonical JSON, schema validation
  NexusTheme           tokens, themes, node styles, contrast checks
  NexusKeys            command registry, key chords, profiles, conflict detection
  NexusInterchange     import and export: Xmind (Zen and XMind 8), OPML, Markdown, Office,
                       MindManager, Mermaid, PlantUML, draw.io, images and PDF to map
  NexusAI              AI features and the model provider layer: Apple's on-device model by
                       default; opt-in providers reach the network only through OpenNexusNet
  NexusAgent           the nexus CLI and MCP server's tools
  NexusNet             HTTP client and share destinations, linked only into OpenNexusNet.xpc
                       on the Mac and into the iPad and iPhone app's own process
  NexusSync            library sync through your own bucket: encryption, merging, history
  NexusReplica         live co-editing: the CRDT behind sessions, invites and the room client
  NexusScene           scenes, text, layers and the renderer that draws them for the canvas
                       and exports (CoreGraphics and CoreText; no AppKit or UIKit)
  NexusCanvas          the editing controller for every platform, the SwiftUI chrome, and
                       on the Mac the AppKit canvas
  NexusTouch           the iPad's and iPhone's canvas, outline, documents, windows and Home
                       (UIKit; the iPhone's layout is the compact size class)
  NexusWidgetsUI       widgets
  nexus                command-line tool
App/                   Xcode projects (thin shells): OpenNexus.xcodeproj for the Mac app and
                       its extensions, OpenNexusiOS.xcodeproj for the iPad and iPhone app
                       (App/iOS)
  tools/               make_project.py, make_ios_project.py, release.sh, axaudit.swift
schema/                published JSON Schema for .nexus files
web/                   the interactive viewer (viewer-core) and the viewer site (viewer-app):
                       opens documents in the browser, share links and invites; an
                       offline PWA. The Obsidian plugin (obsidian) and its test vault
server/                OpenNexus Server: stores share links, relays live sessions (Swift, Docker)
brand/                 the Aperture brand kit: spec (BRAND.md), icons, marks, lockups
scripts/               build-icons.sh (document icon from brand/), lint.sh (what CI lints),
                       build-ios.sh (the shared modules for the iOS Simulator),
                       release-obsidian.sh (the Obsidian plugin's release), and the
                       test-*.sh scripts that run against Docker
Handoff/               design handoff package (brief, artboards, screenshots, specs)
```

## Build and test

Requires Xcode 27 (Swift 6.4) on macOS 27.

```bash
swift test
```

```bash
xcodebuild -project App/OpenNexus.xcodeproj -scheme OpenNexus build
```

```bash
swift run nexus validate path/to/Map.nexus
```

```bash
swift run nexus --help
```

Lint as CI does: Swift formatting, the brand checks (no old logo, document icon up to
date with `brand/`), and no AppKit, UIKit or SwiftUI in the modules the iPad app shares:

```bash
scripts/lint.sh
```

Timing. CI runs the tests that check a time budget on every pull request, one at a time, and
reports them: a missed budget is a warning on the run and doesn't fail it, because a busy
laptop can't say whether a change made the app slower. The budgets are enforced by the
"Timing (quiet)" workflow, on a push to a `perf/…` branch: it runs those tests three times
and fails when one budget is missed in two or more. A budget is an expectation whose message
comes from `timed(…)`; anything else that fails in a timing test fails CI as usual. Here:

```bash
scripts/test-timing.py
```

Build the shared modules, NexusCanvas included, for the iOS Simulator:

```bash
scripts/build-ios.sh
```

Run the iPad app's hosted tests as CI does, in a simulator of their own ("OpenNexus CI iPad", made
the first time) and within six minutes; it reports every test and leaves the UI tests out:

```bash
xcodebuild -project App/OpenNexusiOS.xcodeproj -scheme "OpenNexus iOS" -destination "platform=iOS Simulator,name=iPad Pro 13-inch (M5)" -derivedDataPath .build/ipad-dd build-for-testing
scripts/test-ios.py
```

Build the iPad and iPhone app and run all its tests (the goldens, text and timing checks, the
compact layout, then F1 and the accessibility audits in XCUITest) on the iPad Pro 13-inch
(M5) simulator, then on the iPhone 17 Pro:

```bash
xcodebuild test -project App/OpenNexusiOS.xcodeproj -scheme "OpenNexus iOS" -destination "platform=iOS Simulator,name=iPad Pro 13-inch (M5)"
```

```bash
xcodebuild test -project App/OpenNexusiOS.xcodeproj -scheme "OpenNexus iOS" -destination "platform=iOS Simulator,name=iPhone 17 Pro"
```

The web parts (viewer, site and Obsidian plugin): typecheck, ESLint, Vitest, the builds,
the browser fixtures and Playwright in Chromium and WebKit. Where Obsidian is installed, it
also runs the plugin in a throwaway Obsidian with a profile of its own, so it runs beside
one that's already open:

```bash
cd web && npm run check
```

Share links for real: MinIO and two OpenNexus Servers in Docker, links made against them,
then opened in Chromium and WebKit (needs Docker; everything stays on `127.0.0.1`):

```bash
scripts/test-share.sh
```

Sync for real: MinIO in Docker, the sync property test and the upload and speed checks
through the real network service, then a longer property run in memory:

```bash
scripts/test-sync.sh
```

Live sessions for real: an OpenNexus Server in Docker, four Macs' worth of windows editing
through the real network code, then the server's files searched for anything readable:

```bash
scripts/test-collab.sh
```

The iPad with a Mac for real: MinIO and the relay in Docker; a shared folder and an S3
library edited on both and merged, the iPad joining a session the Mac hosts, and a share
link made on the iPad opened in Chromium and WebKit:

```bash
scripts/test-ipad.sh
```

## Install

Download `OpenNexus-<version>.dmg` from the release, open it and drag OpenNexus to
Applications. It needs macOS 27 on Apple silicon.

A notarized release opens with a double-click. A release that's only signed (no
notarization yet) needs one extra step the first time: Control-click OpenNexus in
Applications and choose Open, or open it once and use System Settings › Privacy & Security
› Open Anyway.

### Updates

From 0.2 on, OpenNexus can update itself. Updates are off until you turn them on: Settings ›
General › Updates, or answer yes when OpenNexus asks on a later launch. You can also choose
OpenNexus › Check for Updates… at any time.

With checks on, OpenNexus looks for a new version about once a day. Turn on "Download and
install updates automatically" to have new versions installed when you quit; otherwise it
asks first. The Beta channel also offers test versions.

The app itself still has no network permission. Sparkle's separate update service fetches
[`appcast.xml`](appcast.xml) from this repository and the DMG from GitHub Releases, and
every update must carry the project's signature before it's installed. Version 0.1 predates
updates, so install 0.2 by hand once.

### Share links

File › Share Link… (⌃⌘S) turns a map, a canvas, a branch or a zone into a link anyone can
open in a browser. The map is encrypted on your Mac and the key is only in the link, so the
place that stores it (your own S3-compatible bucket, a secret GitHub gist, or an
[OpenNexus Server](server/README.md) you run) holds bytes it can't read.

Sharing is off until you turn it on in Settings › Privacy & Data › Network. Even then the
app has no network permission: a separate service, OpenNexusNet, makes every request, only
to the destinations you set up in Settings › Sharing, and Privacy & Data lists each one.

### Sync

Settings › Sync keeps a folder of documents (a library) the same on each of your Macs
through an S3-compatible bucket you own: AWS, Cloudflare R2, Backblaze B2, MinIO and others.
Everything is encrypted on your Mac first; Show Recovery Key… gives the key (as text and a
QR code) to set up your other Macs. Changes from two Macs are merged topic by topic, and
where both changed the same topic, your Mac's version stays until you choose in File ›
Resolve Conflicts…. File › Sync History… restores any earlier version, and deleted documents
can be restored for 30 days. Like sharing, sync is off until you turn it on in Privacy &
Data › Network, and only OpenNexusNet makes its requests.

Folders that iCloud Drive, Dropbox, Google Drive, OneDrive or Syncthing sync work too: when
those apps leave a conflicting copy, opening the document offers to merge it in. Where both
changed the same topic you choose a side; closing the sheet without choosing keeps both, the
copy's on a canvas of its own.

For maps kept in Git, run this once in the repository so Git merges them topic by topic and
shows diffs as outlines:

```bash
nexus git setup
```

Run it again after updating OpenNexus, and commit `.gitattributes`: a repository set up earlier
doesn't merge a map's AI chats this way yet. A merge says so when it runs for the map's other files.

A second worktree or clone of a repository on the same Mac holds files with the ids of the first. The
first time you save one there, OpenNexus gives it an id of its own, which changes one line of its
`manifest.json`. The two then keep their own AI chats and recovery snapshots on this Mac.

### Live sessions (Labs)

File › Collaborate… (⌃⌘L) lets several people edit a document at the same time, each on
their own Mac. Choose an OpenNexus Server from Settings › Sharing and whether the invite
lets people edit or only watch, then send the link. Everyone sees each other's selections
and edits as they happen, every copy ends up the same, and ⌘Z undoes only your own changes.
Everything is sealed with a key that's only in the invite, so the server passes along bytes
it can't read. People without the app see the session's latest view in the browser, a few
seconds behind. End Session deletes what the server kept; everyone keeps their copy. Edits
made to a session's document while it's closed are merged in when it reopens. Turn on "Live
co-editing" in Settings › Privacy & Data › Network first.

"Use Only On-Device AI for This Document" goes with the session: anyone who can edit can turn it
on, for everyone, and every copy keeps it after the session, also for people who join later or
were offline. During the session nobody can turn it off; afterwards each person can, for their
own copy. While a copy isn't up to date with the session (connecting, or offline), its AI requests
use only on-device models, and a copy that misses the end of a session keeps that until you turn
it off. A build from before this can't join a session, and is told to update; the server has
to be updated too.

What a session keeps on your disk (its state, what it last saw in the file, and any "(edited
while closed)" copy) is sealed with the document's password when it has one, and nothing is
written for the session while the document is locked. Two things aren't sealed: what's kept for a
single-file document (`.nexusjson`), and what an earlier version of OpenNexus kept, until you
next open and unlock the document. If sealing those older files fails then (the disk is full, say),
they stay unsealed until a later opening can write the sealed ones, so that no edits are lost. A
password has two more limits in a session: the session keeps the document in memory while it's
locked, until you close it, and everyone you invite gets the content, in a copy that has no
password unless they set one.

Sealed session files say, inside the seal, which document and which file they are and which writing
of it. The latest is noted in the Keychain, so one that's been swapped or replaced with an older
one isn't used.

A single-file document (`.nexusjson`) can't have a password, and a document that has one can't be
saved as one: the file is there to be read. Recovery snapshots follow a document's password when
it's set or changed; one that can't be converted is kept and named. Removing a password never writes
what's sealed in the clear: the open window's chats and session go on in plain files of their own, and
earlier snapshots and chats stay sealed with the password they had, and aren't shown.

AI chats kept on this device (Settings › Privacy & Data › Keep AI chats) are sealed with the
document's password too, except a single-file document's.

A session file that the document's password can't open is kept rather than deleted, the latest
five of each kind, also after you leave the session or it ends. So are chats and snapshots sealed
with a password the document had before. The window says so once for each new set; OpenNexus never tries a
password it remembers on them, and has no way to open them yet. Removing a password leaves it in the
Keychain, if it was remembered, as those files still need it.

### AI and your data

AI runs on Apple's on-device model by default, and then nothing leaves your Mac. Other providers
are opt-in: a local server on your Mac (Ollama, LM Studio), or an API key for OpenAI,
DeepSeek, Kimi, OpenRouter or Anthropic. Cloud providers stay off until you turn one on;
their keys are kept in the Keychain, never in the document or a log. Before a request
leaves your Mac, Data masking replaces the emails, keys, phone numbers and your own patterns
it finds with placeholders, and puts the real text back in the answer. Names are found by
Apple's language tagger, which is best effort: a name it doesn't recognise anywhere in the
request is sent as written. The request goes only to that provider's own host, through
OpenNexusNet like every other network request, and only while Settings › Privacy & Data ›
Network and its AI providers switch allow it. A document set to use only on-device AI refuses
cloud providers. Settings › AI › Providers keeps each provider's key (in the Keychain), its model and
its switch, and Test Connection checks the key with the smallest request the provider
answers: its list of models, with no document text.

Turning a provider on doesn't use it. Settings › AI › Model has one choice for the whole app:
Apple's model, or one provider that is on and set up. The first request to a cloud provider waits
for you to agree, once for each provider, and offers the Data masking switches there. The AI panel
says where the next request goes, and each answer keeps the name of what answered it and how many
items were masked. If you turn the chosen provider off, Apple's model answers and the panel says so.
Ideas that appear by themselves never leave your Mac, and nor does a request for a document set to
use only on-device AI.

### Command-line tool

The command-line tool is inside the app. To use it from Terminal:

```bash
ln -sf /Applications/OpenNexus.app/Contents/Helpers/nexus /usr/local/bin/nexus
```

`nexus bundle` prints the viewer bundle that the browser and Obsidian draw: a map's viewer
copy, or Markdown read as `nexus import` reads it, with each topic's source line.

`nexus export` never writes over a file unless you ask it to. If the `--out` file, the file it
would make beside the map, or any of the `--zones each` files already exists, it names the
file, writes nothing and exits with status 1. Add `--force` to replace what's there:

```bash
nexus export Plan.nexus --to png --force
```

### Obsidian

The OpenNexus plugin opens maps in an Obsidian vault, read-only: `.nexusjson` files in a
tab, `.nexus` packages from their folder's menu, and maps in notes with a ```` ```nexus ````
block. Links in maps open the vault's notes, Copy link to topic makes an `obsidian://` link
back to a topic, and on a Mac with OpenNexus installed it shows any note as a map, converts
notes to maps and opens maps in the app to edit. It makes no network requests. See
`web/obsidian/README.md`; to install it by hand into a vault:

```bash
scripts/release-obsidian.sh --install ~/path/to/vault
```

## Make a release

```bash
App/tools/release.sh
```

This archives a Release build signed with your Developer ID, checks every signature, and
writes `dist/OpenNexus-<version>.dmg` with its SHA-256. It needs a "Developer ID
Application" certificate and `App/Config/Signing.local.xcconfig` naming your team (see
`App/Config/Base.xcconfig`). The version comes from `MARKETING_VERSION` in
`App/tools/make_project.py` (or `VERSION=…`), and the build number from the commit count.

To notarize and staple as well, store a notarytool profile once (an app-specific password
from account.apple.com); the script uses it whenever it exists:

```bash
xcrun notarytool store-credentials opennexus --apple-id you@example.com --team-id ABCDE12345
```

The script also signs the DMG for Sparkle with the EdDSA key in your login keychain (made
once with Sparkle's `generate_keys --account opennexus`; the first signing asks to use it),
and adds the release to `appcast.xml`. `CHANNEL=beta` marks it for the Beta channel. Then
publish it: this tags the build, creates the GitHub Release with the DMG, and only then
pushes the feed, so installed copies are offered the new version. A Beta build becomes a
GitHub pre-release, read from its feed entry:

```bash
App/tools/publish.sh 0.2
```

Keep a backup of the update signing key: without it, installed copies can't be updated.

```bash
generate_keys --account opennexus -x ~/opennexus-update-key.txt
```

`generate_keys` is in Sparkle's `bin/` folder, under the build's
`SourcePackages/artifacts/sparkle/Sparkle/bin`. Store the exported file somewhere safe and
offline, not in Git.

### The Obsidian plugin

```bash
scripts/release-obsidian.sh
```

This builds the plugin, checks that `manifest.json`, `versions.json` and `package.json` agree
on the version and that `main.js` plus `styles.css` is at most 300 KB, and writes
`dist/obsidian/<version>/`: the three files Obsidian installs and a zip of them. Releases
live in a mirror repository, `jvaudio/opennexus-obsidian`, because Obsidian's directory reads
`manifest.json` from a repository's root. Create it once (public, empty), then publish: this
copies `web/obsidian` into it, tags the version and creates the GitHub release:

```bash
scripts/release-obsidian.sh --publish
```

## File format

A `.nexus` document is a folder package of canonical, diff-friendly JSON: `manifest.json`,
one `canvases/<id>.json` per canvas, `theme.json`, and `assets/`. See
[`schema/nexus.schema.json`](schema/nexus.schema.json).

A document that keeps AI on the device says so, as `"ai": {"localOnly": true}`, in `manifest.json`,
in each canvas and in `ai/chats.json`, and is locked if any of them does: its files may arrive one
at a time. A tool that turns this off has to take it out of all of them, and one that merges two
changed copies keeps it if either has it. So does an open window when a change comes in from a
copy that has it. Keys a tool doesn't know
should stay as they are.

## Licence

MIT. See [LICENSE](LICENSE).
