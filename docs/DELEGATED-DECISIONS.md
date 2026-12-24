# Decisions made under delegation

On 2026-12-23 the maintainer, Jerry Voelker, asked the supervising agent to make the open product
decisions itself, on its own recommendations, and to record each question, the decision and the
reasoning. This is that record. Every entry is also a row in `docs/DECISIONS.md` under the same
number and a comment on its ticket.

Each decision stands until the maintainer changes it. To reverse one, say so on its ticket; the
entry then gets a line saying what replaced it. "Options" lists what was on the ticket when the
decision was made; the first words of "Decision" say which was taken.

Still the maintainer's, and not decided here: buying and naming the viewer domain (OPN-89),
sending OpenAI's interest form (OPN-133), merging to `main` and releasing, signing and TestFlight
(OPN-51), and every check that needs a person at the running app, a device, or a live account.

## 0.5 line

### D724 · What closing the resolve sheet does with clashes still open (OPN-324)
- **Question:** When the resolve sheet is closed with clashes unresolved, what happens to the conflict copies?
- **Options:** A, keep both versions of each open clash on an extra canvas, in one undo step, then finish the copies. B, leave the copies, remembered as "merged, clashes open", and offer only their clashes next time. C, no Later for copies: closing applies the current choices and keeps both for the rest.
- **Decision:** A. Closing keeps both versions of every clash still open, on an extra canvas titled with the copy's label, as one undo step, and then finishes the copies (Trash, or remembered as in OPN-325). The button says what it does: "Keep Both" replaces "Later" while clashes are open, and a toast says how many things were kept and that ⌘Z undoes it.
- **Reasoning:** Nothing is hidden and nothing is offered twice. B needs a hidden snapshot per copy and a second kind of remembered state; C takes away a choice without saying so.

### D725 · Whether the memory of merged conflict copies travels with the document (OPN-336)
- **Question:** A copy merged on one device is offered again on another device that syncs the same folder. Should the "already merged" memory be stored in the document?
- **Options:** (a) a field in the document; (b) a small file beside the copy; (c) leave it per device.
- **Decision:** (c). The memory stays per device. Revisit (a) at the 1.0 file format freeze (OPN-30).
- **Reasoning:** The case is narrow: a merged copy that could not be moved to the Trash (a read-only folder), seen by a second device. That device offers it once more; merging it there loses nothing, but it can bring back topics deleted on the first device since, which the person sees and can undo. (a) changes the file format for that case, and (b) fails in the same read-only folders where the Trash failed.

### D726 · Bounding "(changed on disk)" canvases (OPN-337)
- **Question:** When repeated clashes cannot reuse the last copy canvas, where do the file's earlier values go so the number of copy canvases stays bounded?
- **Options:** A, fold into one copy canvas per canvas, keeping each value that would be lost under a dated heading. B, cap the copies and move older ones to a side document. C, pause merging a topic that keeps clashing.
- **Decision:** A. There is one copy canvas per canvas. When a new clash cannot reuse it, the new copy takes its place, and every topic whose earlier value would be lost keeps that value as a subtopic under a heading topic named for when the file was read ("From the file at 14:02", in the reader's time format). A copy someone has open or has edited is never touched.
- **Reasoning:** It bounds the document without dropping a value and without a second file that exists on one device only (B). C is the largest change and only works if autosave also stops writing that topic.

### D727 · The presence race when a copy canvas is reused (OPN-338, item 4)
- **Question:** May a copy canvas be replaced while another editor is connected?
- **Options:** A, accept the race and write it down. B, reuse a copy canvas only when no other editor is connected. C, rewrite the old copy in place. D, bring a removed canvas back when an edit for it arrives.
- **Decision:** B. A copy canvas is reused or folded (D726) only when no other editor is connected to the session; otherwise a new copy canvas is added.
- **Reasoning:** The race then cannot happen. The cost is more copy canvases during shared sessions, and D726 folds them once the document is edited alone again. D changes the rule for every canvas deletion.

### D728 · No-replace writes on volumes without an atomic exclusive rename (OPN-295)
- **Question:** What do MCP `create_map` and `export` do where the volume has no `RENAME_EXCL`?
- **Options:** 1, refuse to write there. 2, as 1 but single files go in with `link` then `unlink`. 3, keep today's check-then-move there, documented as not atomic on those volumes.
- **Decision:** 3, with `renamex_np(RENAME_EXCL)` used wherever the volume supports it.
- **Reasoning:** It closes the window on every volume the app is normally used on (APFS, HFS+) and takes nothing away elsewhere. Refusing would stop the tools working on network and FAT volumes to prevent a race that needs another writer in the same instant.

### D729 · Whether `nexus export` replaces files (OPN-294)
- **Question:** The command line writes over `--out`, the file beside the map and `--zones each` files. Should it?
- **Options:** keep overwriting; refuse by default with a flag to replace.
- **Decision:** Refuse by default. `nexus export` stops with a non-zero exit and a message naming the file when a target exists; `--force` replaces. The rule covers `--out`, the default file beside the map, and each `--zones each` file (all are checked before any is written).
- **Reasoning:** It matches the MCP export, which never replaces (OPN-285), and the usual command-line convention. A script that relied on overwriting adds one flag; a person who mistyped a path loses nothing.

### D730 · What a password protects during a live session (OPN-348)
- **Question:** A live session keeps `replica`, `base`, `base-next` and "(edited while closed)" copies of an encrypted document on disk unencrypted. How should they be stored?
- **Options:** 1, seal them with the document's key and encrypt the copies. 2, keep nothing on disk for an encrypted document. 3, leave them and say so.
- **Decision:** 1. The session's files and the "(edited while closed)" copies of an encrypted document are sealed with the document's key. Locking drops the key, so nothing is written for the session while the document is locked: what arrives then stays in memory and is written at the unlock, and after a quit while locked it comes back from the session on rejoining. No session key is kept in the Keychain. Content the session holds in memory while locked stays as it is; that limit is written into the privacy text, and whether locking should also leave the session is filed for the release that takes live sessions out of Labs (OPN-27).
- **Reasoning:** A password that leaves a readable copy beside the encrypted file is not what a person setting one expects, and option 2 gives up offline work. Keeping a second key so writes can continue while locked would leave the means to read the document on disk exactly when the person has asked for it to be locked.
- **Limit found in review (2026-12-24):** what other participants send while the document is locked is held in memory only. If the app quits while locked and the host ends the session, or the room expires (seven idle days by default), before this device rejoins, those edits do not reach this copy; they remain in the other participants' documents. Before this decision they were on disk, unencrypted. The limit is accepted and written into the plan's known gaps.

### D731 · One file in two iPad windows (OPN-305)
- **Question:** How are two windows on one file kept from overwriting each other's edits?
- **Options:** A, bring the open window forward instead of opening a second. B, one shared document for every window on the file. C, make the second window read-only.
- **Decision:** A. Opening a file that a connected scene already shows activates that scene and leaves this window on Home with a toast. "Same file" is decided by file identity (`CollabCenter.match`), not by path. The ticket's acceptance asked for read-only or shared; it is met by there never being a second window, and that change to the acceptance is this decision.
- **Reasoning:** It removes the data loss with a small change and is what the Mac does. B touches every iPad document path and needs an answer for undo across windows; C is easy to get half right, and edits accepted but not kept are the same loss.

### D732 · The Mac's secondary text colour (OPN-287)
- **Question:** The Mac's `.chromeSecondary` measures 3.10:1 in Light Mode against a 4.5:1 bar. Which colour replaces it?
- **Options:** A, AppKit's `secondaryLabelColor` (3.95:1, fails). B, the greys the iPad and the Settings rows already use (6.71:1 light, 7.91:1 dark). C, a custom #707070 in light (4.94:1), system colour in dark.
- **Decision:** B. The Mac's secondary chrome text uses `settingsSecondary`'s greys in light and dark. The measuring test gains the 4.5:1 threshold for the opaque backgrounds. The Mac's tertiary text (4 uses, about 1.9:1) is a separate ticket.
- **Reasoning:** B passes with room to spare on every measured background, including the under-page grey where C clears the bar by 0.07, adds no new colour, and gives the Mac and iPad one grey. Its cost is that it does not follow vibrancy; legibility comes first for 11 to 13 point text.

### D733 · Image import when Vision's accurate recogniser stops working (OPN-331)
- **Question:** When every accurate text request fails until relaunch, what does image import do?
- **Options:** fall back to the fast recogniser; tell the person to relaunch; leave it.
- **Decision:** Fall back, and say so. When the accurate recogniser fails, that import is read with the fast recogniser, and the import report carries a line saying the text was read with the faster recogniser and may be rougher. If the fast one fails too, the error says to quit and reopen OpenNexus.
- **Reasoning:** A rougher map the person can fix beats an import that fails with no way forward but a relaunch they have no reason to guess. The report line keeps D482's promise honest: the outline rules were tuned on the accurate recogniser.

### D734 · Timing tests and the CI Mac (OPN-341)
- **Question:** (1) How is the CI Mac kept from failing timing tests? (2) Do timing tests block a merge? (3) Does the workflow carry on when only the timing step fails?
- **Options:** (1) keep the Mac awake by hand, hold a power assertion per job, use a clock that stops during sleep, or move CI. (2) block, block only changes to measured code, or report only. (3) stop or carry on.
- **Decision:** (1) The per-job power assertion stays (pull request 56), and test deadlines and latency measurements move to a clock that stops while the machine sleeps. (2) Timing tests block a merge like any other test. (3) The workflow carries on to the server, web and app-build steps when only the timing step fails, and the run still ends red.
- **Reasoning:** The intermittent failures were the Mac sleeping, not the code, and that is fixed at the cause; the budgets are product promises, so a red one is a defect or a wrong budget, never noise to wave through. Carrying on means one run reports everything that is wrong.

### D735 · Closing the Obsidian "A3" intermittent failure (OPN-333)
- **Question:** The cause of the one failure was never found. Keep the ticket open?
- **Options:** keep waiting for a recurrence; close with the evidence there is.
- **Decision:** Close it. The plugin's two silent dead ends are fixed, the test passed 50 runs in a row on the CI Mac, a failure now reports what Obsidian did, and the CI Mac's sleeping, found later, is the likely cause. A recurrence reopens it with that report.
- **Reasoning:** The acceptance asked for the cause or evidence; there is no failure left to study, and an open ticket with nothing to do hides the ones that have.

### D751 · The on-device latency test while the CI Mac is busy (OPN-311, OPN-314; amends D734)
- **Question:** `firstGhostUnderOneAndAHalfSeconds` takes one sample of Apple's on-device model. On 2026-12-24 it failed on two documentation-only pull requests (4.14 s and 2.91 s against 1.5 s) and passed on others in the same hour (1.03 s). Does a run that is red from this test alone block a merge?
- **Options:** run again until it passes; block every merge until it passes; treat it as a measurement of the machine until the test is fixed.
- **Decision:** Until OPN-314 has said what the test should measure on a busy Mac and the test is changed, a run whose only failure is this test does not block a change that does not touch NexusAI, provided every other step has a result for that change, or the change is documentation only. Each such failure is recorded on the pull request and on OPN-311. The rest of D734 stands: every other timing test blocks. OPN-314 is started now.
- **Reasoning:** The test failed and passed on changes that cannot affect it, on a laptop that had been running CI for hours, so on those runs it measured the machine. Running again until it passes hides that, and blocking on it stops all work for something no change caused. Saying what it measures and fixing the test is the honest course.

### D752 · Tests that need Apple's accurate text recogniser when it is not working (OPN-331; amends D734)
- **Question:** On 2026-12-24 Vision's accurate recogniser failed on the CI Mac with `CRImageReaderError error 1`, in the long parallel test process and also in fresh serial ones (two of three serial runs), and worked again fifteen minutes later. Every test that reads a real picture then fails. What does such a run mean?
- **Options:** keep failing the run; run those tests again until they pass; run them only when a probe shows the recogniser is working.
- **Decision:** Before the real-Vision tests, the suite makes one plain accurate request on a generated picture, through Vision directly and not through OpenNexus's import code. If that probe fails, the real-Vision tests are skipped for that run, the job prints a warning annotation naming how many were skipped and why, and the run is not red for them. If the probe passes, they run and block as any test does. The tests of the fallback itself (D733), which inject a recogniser that fails, always run. The real-Vision tests have their own named step in `ci.yml`, apart from the timing tests. Why the recogniser fails on that Mac is a ticket of its own.
- **Extended 2026-12-24, after it was built:** the recogniser can also fail partway through a test process, after the probe has passed. So when a real-Vision test fails with the recogniser's own error, the probe is made again at that moment: if it fails too, that test is skipped with the same warning; if it passes, the test fails.
- **Reasoning:** A probe that does not go through the product's code separates "this Mac's Vision is down" from "our import is wrong": the first is not something a change caused, and the second still fails the run. It is the same rule the on-device model tests already follow (they run only where Apple Intelligence is ready). Skipping silently would hide a real fault, so the skip is counted and shown.

### D754 · Where the timing budgets are enforced (OPN-341; replaces part 2 of D734 and D751)
- **Question:** D734 said timing tests block a merge like any other test, on the belief that the CI Mac's sleeping was the only cause of their intermittent failures. On 2026-12-24, with the laptop running CI back to back for hours and awake throughout, `firstGhostUnderOneAndAHalfSeconds` failed on documentation-only changes, and `typingStaysFastWhileALibrarySyncs` failed with the quiet-state median itself at 13 ms. A single laptop that is also busy cannot say whether a change made the app slower. Where are the budgets enforced?
- **Options:** keep blocking every pull request; run again until green; excuse tests one at a time; report on every pull request and enforce on a quiet machine.
- **Decision:** The timing tests run on every pull request in their own step and report: each budget missed is a warning annotation with its figure, and the run is not red for them. The budgets are enforced by a quiet run: a workflow that runs the timing tests alone, three times, on a push to a `perf/**` branch, and is red when a budget is missed in two of the three. The supervisor pushes each integration branch's head there when nothing else is queued, after merges that touch measured code and before any release; a red quiet run is a defect and blocks further merges into that branch's measured code, and blocks a release. The ticket's acceptance line "a red timing step still leaves the run red" is replaced by this. D751's special case is no longer needed; D752 (the Vision probe) stands.
- **Reasoning:** A measurement taken on a busy laptop measures the laptop. Blocking on it stops work for nothing a change did, running again until green hides it, and excusing tests one by one is the same thing slower. Reporting on every run keeps the figures visible; enforcing on a quiet machine is the only place the budgets mean what they say.

## 0.6 line

### D736 · Which provider answers (OPN-125)
- **Question:** When several AI providers are on, which one answers a request?
- **Options:** one explicit choice for the app; the last provider turned on; a choice per document.
- **Decision:** One explicit choice for the whole app, `ai.provider`, made in Settings › AI and defaulting to Apple's on-device model. Turning a provider on does not choose it. A locked document always uses on-device models (D679). There is no per-request choice in 0.6 and no silent fallback to another cloud provider.
- **Reasoning:** The person can always say where their requests go. "Last turned on" hides that, and a per-document choice needs file format and interface work for little gain.

### D737 · Ghost ideas and cloud providers (OPN-125)
- **Question:** May ghost ideas that appear by themselves after a pause go to a cloud provider?
- **Options:** idle ghosts follow the chosen provider; idle ghosts stay on Apple's model.
- **Decision:** Idle ghosts never leave the device: with a cloud provider chosen they run on Apple's model when it is available and otherwise stay silent. Ghosts asked for with ⌥Space go to the chosen provider and show its badge.
- **Reasoning:** Sending without a click is a surprise, it spends plan allowance, and a cloud round trip through the helper and masking will often miss the 1.5 second budget for the first ghost (D81).

### D738 · Where the ChatGPT sign-in listener runs (OPN-178, OPN-129)
- **Question:** Which process listens on 127.0.0.1 for the sign-in callback?
- **Options:** the network helper `OpenNexusNet.xpc`, loosening the test that it has no server entitlement; a separate listener-only service.
- **Decision:** A separate service, `OpenNexusAuth.xpc`, with `network.server` and no `network.client`. `NetworkPrivacyTests` is edited to name exactly that exception and gains `onlyTheAuthServiceListens`. The ticket's "in the network helper" is replaced by this.
- **Reasoning:** The helper that can reach the internet still cannot accept connections, and the process that accepts one cannot send anything out, so neither can be turned into a relay. D313 says the privacy test is never loosened silently; this records the one narrow change. Two assumptions are checked on the Mac before the flow is called done: that listening needs the server entitlement, and what happens when port 1455 is taken.

### D739 · Consent, privacy summary and refusal wording (OPN-171, OPN-172, OPN-345 item 5)
- **Question:** What do the consent sheet, the privacy summary and the two new refusals say?
- **Options:** the wording proposed in `docs/plans/0.6-ai-routing.md`; other wording.
- **Decision:** The proposed wording is adopted as version 1. Consent: "Send AI requests to <Provider>? For documents not locked to this <device>, OpenNexus sends <Provider> the map's titles, labels, notes (if Let AI read notes is on) and your question. <Masking line>. <Provider>'s terms apply." with Cancel and "Send to <Provider>". Privacy summary while a cloud provider is chosen: "Documents never leave this <device> unsealed. AI prompts go to <Provider> only because you chose it in Settings › AI, masked as set in Privacy & Data, and never for documents locked to this <device>." Refusals: "This provider is turned off in Settings › AI." and "You haven’t agreed to send AI requests to this provider yet." The device word comes from the existing per-device text (OPN-54). Any later change to the consent text raises its version, which asks again (D697).
- **Reasoning:** Each sentence says only what the code does and names what is sent. Keeping today's summary would be false once routing is on. The maintainer can reword any of it; the version makes that safe.

### D740 · Whether encrypted documents start locked to on-device AI
- **Question:** Should setting a password also turn on "Use Only On-Device AI"?
- **Options:** yes, with a note; no.
- **Decision:** Yes. Setting a password on a document that has none turns the lock on and says so in one line; the person can turn it off with the usual control.
- **Reasoning:** One toggle that may surprise is a smaller harm than sending a document to a cloud provider after its owner chose to encrypt it.

### D741 · The AI lock in a live session (OPN-334)
- **Question:** How does a lock set by one participant bind the other participants' copies?
- **Options:** carry the lock in the session as document metadata; or make every copy that has been in a session stay locked until its owner unlocks it.
- **Decision:** Carry it in the session, as a document-level entry in the replica that the room client, the relay's stored state and reopening all handle. A build that does not understand the entry cannot join: the session's protocol version is raised and an older participant is told to update. This lands before routing is turned on (R4). Until it does, D680 holds: in a session every participant counts as locked.
- **Reasoning:** The lock is the document owner's promise, so it has to follow the document. Locking every co-edited copy by default would teach people to unlock without thinking. An older build that silently dropped the entry would leave an unlocked copy of a locked document, which the ticket rules out; live sessions are still a Labs feature, so refusing old builds costs little.

### D742 · Local AI servers that may forward to the cloud (OPN-343)
- **Question:** A provider at a loopback address may forward requests to a cloud service. Does the document lock refuse it, do consent, the switches and masking apply, and what does the app say?
- **Options:** (a) treat every local server as a cloud provider unless the person confirms it is local only; (b) refuse model names known to be cloud under the lock, accepting that a proxy cannot be detected; (c) keep today's rule and say plainly that a local server may forward.
- **Decision:** (b) and the wording of (c). A request to a loopback server counts as on-device unless its model is one the server marks as cloud (Ollama's `:cloud` and `-cloud` names, and any model a server's own listing marks remote). A cloud-marked model is treated as a cloud provider in every way: refused under the lock with a line saying why, and otherwise subject to consent, the network switches and masking. The panel and the privacy summary call a local server "a server on this <device>" and say that OpenNexus cannot see whether it forwards requests. This narrows D558 and D563.
- **Reasoning:** It closes the one case the app can detect, where "on-device" would be plainly false, without a new setting. (a) asks every local-model user to vouch for software they cannot inspect either, and adds a control whose answer the app cannot check. Honest wording covers the proxy the app cannot detect.

### D743 · How an adopted provider names its host (OPN-344)
- **Question:** By which mechanism do an adopted provider's consent host and transport come from the provider?
- **Options:** the provider states its own host and sends only through the network it was adopted with; or adoption accepts only NexusAI's own adapter types.
- **Decision:** The first. The host is an internal NexusAI requirement the provider itself meets (`ResponsesProvider` from its profile's host), and an adopted provider sends only through the `ProviderNetwork` it was adopted with.
- **Reasoning:** The caller can then neither name a friendlier host for consent nor send around the network log and allow-list, and the rule still allows a future provider type.

### D744 · The ChatGPT plan route while OpenAI's terms for it are unclear (OPN-130, OPN-132)
- **Question:** No OpenAI page says whether plan-route requests follow the account's ChatGPT data controls, and the programme is described for selected commercial partners. Is the route built and offered?
- **Options:** hold the route until OpenAI answers; build it behind its own switch.
- **Decision:** Build it behind its own switch row in Settings › AI, off by default, with the API-key route always available. Its consent text says that requests use the ChatGPT plan, that OpenAI's data controls for the account apply as OpenAI defines them, and that OpenNexus cannot confirm how they apply to this route. The switch is not turned on by default in any release until OpenAI has answered the interest form (OPN-133, the maintainer's to send).
- **Reasoning:** The maintainer asked for this sign-in early and is the only user today, so building it costs nothing a later answer cannot undo. Saying what is unknown is honest; guessing either way is not.

### D745 · How layouts stay consistent across platforms (OPN-153)
- **Question:** Do the apps and the web lay out auto-layout canvases themselves, or do the default themes ship the same open fonts everywhere?
- **Options:** each device lays out with its own fonts; ship the same fonts on every platform.
- **Decision:** Each device, and the browser, lays out auto-layout canvases itself with its own fonts, as the iPad already does against the Mac. An exported file is drawn by the device that exports it. The WebAssembly measurement (OPN-154) reports the text match rate; it is not a gate. Shipping fonts is looked at again at the 1.0 format freeze if shared diagrams are reported to look different.
- **Reasoning:** It is the simpler rule and the one already in force between Mac and iPad. Bundled fonts would change how every existing document looks and add megabytes to each platform to make wraps identical, which nobody has asked for.

### D746 · The budget for the first diagram-type lookup (OPN-323)
- **Question:** What budget applies to the first lookup, and which loading design meets it?
- **Options:** decode only id and type of each starter at load; or a lazily filled, thread-safe starter store.
- **Decision:** The first lookup costs no more than reading the manifests alone (the ticket's own bar, 2.4 ms measured). Starters load on first use through a lazily filled, thread-safe store; the three starter checks run in the test suite and on first use, no longer at load.
- **Reasoning:** The acceptance already sets the bar, and the cheaper option still reads every starter file at launch. A bad built-in package is caught by tests before it ships, so nothing is lost by checking later.

### D747 · The C4 text format (OPN-199)
- **Question:** Does the C4 type round-trip through PlantUML C4 or Mermaid C4?
- **Options:** PlantUML C4; Mermaid C4.
- **Decision:** Mermaid C4 (`C4Context`, `C4Container`, `C4Component`), import and export.
- **Reasoning:** The class and ER types already round-trip through Mermaid with one importer and exporter pattern, and Mermaid text can be checked against Mermaid's own parser. PlantUML would be a second importer for one type. A PlantUML C4 export can be added later without changing this.

### D748 · An in-process MLX engine (OPN-165)
- **Question:** Does 0.6 add MLX as a Swift package dependency with model downloads?
- **Options:** add it; reach local models only through Ollama and LM Studio.
- **Decision:** Not in 0.6. Local models are reached through Ollama and LM Studio servers. The MLX row stays shown and disabled (D82), OPN-165 is deferred, and OPN-123 is done when a map is generated on Ollama and on LM Studio.
- **Reasoning:** The package has no external dependencies and gives that as a reason elsewhere (D367); MLX would be the first, with a model downloader the network rules (D313) do not cover. Both servers already run MLX and llama.cpp models, so the person loses no model, only one way of hosting it.

### D749 · What counts as the keys-only "UI test" for the new types (OPN-138 to OPN-142)
- **Question:** The tickets say "built keys-only in a UI test", and UI tests cannot run on the CI Mac until it has Automation permission (OPN-82). What stands in?
- **Options:** wait for XCUITests; accept a hosted keys-only test.
- **Decision:** A test that sends real key events to the real canvas view in an offscreen window (`CanvasHarness`) counts as the keys-only test for these tickets. XCUITests for the types are added with OPN-44 once the permission exists.
- **Reasoning:** It exercises the same responder chain and commands, and it runs in CI on every change; an XCUITest that cannot run proves nothing. What it does not show (menus, focus in a real window) is listed on each ticket as a hand check.

### D750 · Closing the one-off canvas test process death (OPN-346)
- **Question:** The process died once, its evidence has expired, and the acceptance allows closing only as a memory kill with evidence. Keep it open?
- **Options:** wait for a recurrence; close with a written reason.
- **Decision:** Close it. The stack overflow fixed in pull request 64 (OPN-339) is the likely cause, failed jobs now print what macOS recorded (pull request 72), and a recurrence reopens it with a crash report attached.
- **Reasoning:** Nothing more can be learned from a death with no report, and the next one will come with one.

### D753 · A local server whose model listing has not been read (OPN-343; extends D742)
- **Question:** D742 treats a local server's model as on-device unless the server's listing marks it as cloud. The security review of pull request 87 showed that "listing never read" and "nothing marked" are the same state in the code: a cloud model copied under a plain name (`ollama cp gemma4:cloud helper`), on a server never listed since launch, would receive a locked document's text.
- **Options:** leave it for the slice that turns routing on; treat an unread listing as unmarked; treat an unread or unreadable listing as unknown and fail closed.
- **Decision:** Fail closed, in the guard, now. For a local server that has a way to mark cloud models (Ollama), the listing must have been read successfully in this launch before a request to it counts as on-device; it is read when the provider or model is chosen and before the first request. Until it has been read, or if it cannot be read, the model counts as cloud-marked: refused under the document lock with a line saying OpenNexus could not check where the model runs, and otherwise subject to consent, the switches and masking. A mark of any type that is not empty counts as a mark. A server with no such marks in its API (LM Studio) is unaffected, and the wording of D742 already says OpenNexus cannot see whether a local server forwards.
- **Reasoning:** The lock is a promise; where the app cannot know, it must not guess in the direction that sends a locked document out. Reading one small listing before the first request costs a few milliseconds on the same machine.
