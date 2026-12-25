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

### D771 · Where a transition's event, guard and action live (OPN-140, OPN-194)
- **Question:** A state machine's transition has an event, a guard and an action. Do they get fields of their own in the model?
- **Options:** three new fields on the relationship; one label, typed as `event [guard] / action`.
- **Decision:** A transition is a relationship of kind `transition`, and its event, guard and action are its label, exactly as typed. Nothing is added to the saved model.
- **Reasoning:** No stored property may be added to a saved type without a format change (OPN-339), and Mermaid itself keeps them as one label, so a round trip loses nothing. An older build opens the file and keeps the values. Separate fields can be parsed out of the label later without changing files.

### D772 · What Tab does on a state (OPN-195)
- **Question:** In the keys-only flow, what does Tab on a selected state add?
- **Options:** a sibling state with no transition; the next state plus its transition, naming the transition first.
- **Decision:** Tab adds the next state and the transition to it, and the transition's label is typed first, then the state's name.
- **Reasoning:** A state machine is read as "on this event, go there", and the commonest step becomes one key. It matches the class and ER types, where Tab also adds the related element with its relationship.

### D773 · What a composite state is (OPN-194)
- **Question:** How is a state that contains states represented?
- **Options:** a new container kind; the existing boundary.
- **Decision:** A composite state is a boundary. It already nests, has a title, and can be the end of a relationship.
- **Reasoning:** No new shared code and no new saved kind; Mermaid's `state X { … }` maps onto it both ways.

### D774 · Starts and ends Mermaid's `[*]` cannot stand for (OPN-196)
- **Question:** Mermaid has one `[*]` per composite for start and end. A diagram can hold a start or end that `[*]` cannot express (a second one, or one with a name). What is exported?
- **Options:** drop it; export it as a named state carrying an OpenNexus style class, read back as a start or end on import.
- **Decision:** Export it as a named state with an OpenNexus style class. On import, the start is placed first; every other state keeps its place.
- **Reasoning:** Nothing typed is lost, the file is still valid Mermaid that shows the name, and OpenNexus gets the kind back.

### D775 · Merging the state type with two invalid-export cases open (OPN-140)
- **Question:** The independent review of pull request 92 found that a composite state titled "as" and a diagram note beginning with "as" export text Mermaid refuses, and that importing `[*] : text` drops the text without a report line. Hold the merge?
- **Options:** fix in the pull request (another full run on the one CI Mac); merge and fix with the ER type's open Mermaid name cases (OPN-351, OPN-352).
- **Decision:** Merge. The three cases are one ticket, done together with OPN-351 and OPN-352 by one agent, with Mermaid's own parser in the test loop.
- **Reasoning:** The acceptance (built by keys, round trip) is met and 3,000 random machines failed only on these two exports. The ER type merged on the same terms, and all of them are the same job: one shared rule for names Mermaid reserves. The app has one user and no release is due before the plan is complete.

### D776 · Is the kit's exit gate "adding a type touches no shared switch statements" met? (OPN-9 epic, OPN-353)
- **Question:** Three types have now been added. None needed a switch on the diagram type, but each added a case to two existing switches: the Mermaid export flavour and the Home thumbnail drawing.
- **Options:** declare the gate met, since neither switch is on the type; count it as not yet met and remove the two switches.
- **Decision:** Not yet met. Both become registrations the type makes for itself (an exporter registered per flavour; the thumbnail drawn from the package), tracked on OPN-353 together with the guide corrections the review found. The remaining types (network, C4) are built after that, so they prove the gate.
- **Reasoning:** The gate exists so that a contributor can add a type without editing shared code. Two files that every type must edit are exactly what it was written to rule out, whatever the switch is keyed on.

### D777 · The edge-routing algorithm (OPN-10 epic; OPN-203, OPN-204)
- **Question:** Technical diagrams need right-angled edges that avoid nodes and each other, inside the 50 ms reflow bar for 1,000 nodes. Which algorithm?
- **Options:** A, a sparse grid or visibility graph searched with A* and nudged afterwards; B, tracks in the channels between the layout's ranks ("RankRouter"); C, a libavoid-style full visibility graph.
- **Decision:** B. Routes are computed, never stored. Routing stays inside the 50 ms reflow bar, with its own ceiling of 10 ms in the debug build for 1,000 nodes and 1,200 edges, measured in the first slice. Built in the seven slices of `docs/plans/0.6-edge-routing-design.md`. While a node is dragged, routes are adjusted at their ends and recomputed on drop.
- **Reasoning:** Every technical canvas is already laid out in ranks, so the strips between ranks are known to be empty and no search is needed. A prototype routed 1,000 nodes and 1,499 edges in about 3 ms optimised and 10 to 12 ms unoptimised with no edge through a node and no shared segment; A took 209 to 452 ms optimised and seconds unoptimised, which is how CI builds. B is the only one that can make room, because it runs before ranks get their positions. It is integers and sorting only, so it is deterministic and can run in the web engine. C is the most capable and several times the size, for a free-placement mode the app does not have (D60). What B gives up is in D779.

### D778 · Which diagram types are routed, and whether existing documents change (OPN-204, OPN-147)
- **Question:** Routes are not stored, so turning routing on for a type changes how every document of that type looks. Who gets it, and when? And do a threat model's curved red lines become right-angled?
- **Options:** every elbow line everywhere; types whose package asks for it; new types only. For existing documents: all types in 0.6; a per-document switch; new types now and the rest later.
- **Decision:** A type is routed when its package says so (one key). The new types (class, ER, state, then network and C4) turn it on first. The existing types (architecture, DFD, threat model, swimlane, flowchart) follow in 0.6, one pull request each with regenerated reference images and a contact sheet, after the routing gate is met; that work may slip without blocking the gate. No per-document switch. Threat lines stay curved.
- **Reasoning:** A contributor's type gets routing with one key, and each change of appearance is one reviewable change. A per-document switch would add a stored field and two looks to maintain for an app with one user. This narrows D504 (existing documents' layouts unchanged), knowingly: the frames mostly stay where they are (no starter needed a wider gap in the prototype) and only the lines change. Threat lines mark an attack, not a flow, and are drawn curved on purpose.

### D779 · Where routing does not apply, and what is drawn when there is no route (OPN-204)
- **Question:** RankRouter needs ranks. What about mind maps, free-layout canvases, and edges that end on a zone, boundary or summary? And what is drawn if no route is found?
- **Options:** today's geometry; build the grid search for those cases; hide or flag an unrouted edge.
- **Decision:** They keep today's geometry, and an edge with no route is drawn as today's elbow. A test counts unrouted edges in the starters and expects none. Starters for the new types connect nodes, not zones. A ticket records the grid search as the way to add free-layout routing later behind the same `Route` type.
- **Reasoning:** No route can only come from bad input, and a missing edge is worse than a crossing one. Building a second router for canvases that have no layout is a large job nobody has asked for.

### D780 · May an ER relationship end on a column? (OPN-145)
- **Question:** OPN-145 wants ports that know the shape and type, and its example is an ER relationship drawn to the column it refers to. The ER package refuses relationships to columns today.
- **Options:** keep refusing and pick the row whose foreign-key name matches; allow it and export to Mermaid as the entity; entity ends only in 0.6.
- **Decision:** Allow it. The line ends at that column's row; Mermaid export writes the relationship to the entity and its report says the column was not kept.
- **Reasoning:** The person says which column; matching by name guesses and is wrong for composite and renamed keys. Entity-only would leave the ticket's own example unmet.

### D781 · Backward edges, and whether a layout may spread to make room (OPN-203, OPN-146)
- **Question:** Does an edge that runs against the flow go straight back or loop round? May the router widen the gap between ranks?
- **Options:** direct or looped; widen up to a cap, or never (tracks squeeze).
- **Decision:** Direct by default (class, ER, DFD, architecture, network, C4); looped for flowcharts and state machines, chosen by the package. Gaps may widen up to six times the normal gap for tracks and labels; beyond that the tracks close up.
- **Reasoning:** Direct is shorter and reads correctly where direction carries no order; in a flowchart or state machine, entering a step from below reads as the wrong way. Without room neither lines nor long labels can be kept apart, and the cap stops one crowded gap from stretching a diagram.

### D782 · A copy canvas edited on a device that was offline when it was folded (OPN-337, OPN-338; amends D727)
- **Question:** D727 folds a "(changed on disk)" copy canvas only when nobody else is connected. The independent review of pull request 94 showed what that misses: the iPad, offline, edits a copy canvas; the Mac, alone and live, folds it; when the iPad reconnects its edit goes into a canvas that is no longer placed, and nobody is told. And because new canvases reuse freed ids, that edit can instead land on a newer copy and overwrite the file's latest value there.
- **Options:** record it as a limit; never fold automatically; give copy canvases ids that are never reused, and bring a folded copy back when an edit for it arrives.
- **Decision:** The third. A copy canvas gets an id that is never used again in that document. When an edit arrives for a copy canvas that was folded away, the canvas is placed again as it was with that edit, next to the current copy, and a line says so. Until that is built and tested, pull request 94 does not merge.
- **Reasoning:** The one person using the app edits on a Mac and an iPad that is often offline: this is the common case, not a corner. D727 rejected "bring a removed canvas back" because it would change every canvas deletion; limited to copies this mechanism removed, it changes nothing else. Losing an edit silently is the one outcome this whole line of work exists to prevent.

### D783 · Details of closing the resolve sheet and of folding (OPN-324, OPN-337; under D724, D726)
- **Question:** Five choices the engineer proposed, and three faults the review found in the same code.
- **Options:** as proposed, or otherwise, for each.
- **Decision:** As proposed: a choice made in the sheet but not applied counts as still open when it closes (so it is kept both ways); closing a sync merge's sheet keeps "Later" (D724 is about copies); each topic gets its own "From the file at …" heading rather than one for the canvas; being offline, and anyone connected including watchers, stops folding; canvas settings and place-bound fields are kept as readable fields. Added from the review: a canvas's title is one of the values a fold must keep; closing the sheet finishes (trashes) a copy only if everything the copy added is in the document at that moment, otherwise the copy is left as "Later" leaves it; and a topic whose only difference is a link rewritten for the copy is not a lost value and gets no heading.
- **Reasoning:** Each proposal is the choice that hides nothing. The three additions are the same rule applied to cases the first version missed: nothing a person wrote may disappear without being somewhere they can find it.

### D784 · One window per file on the iPad: the details (OPN-305, OPN-350; under D731)
- **Question:** The engineer proposed five choices for pull request 93, and the independent review found three ways the result could still put one file in two documents or interrupt an edit.
- **Options:** as proposed; as proposed with the review's corrections; hold the ticket until it can be tried on a device.
- **Decision:** As proposed, with corrections. Accepted: a window already showing another document keeps it and shows the toast there; the two import entries share one path; if a file's identity cannot be read, its name decides. Corrected: a window that has gone (closed in the app switcher, or reclaimed by the system) holds nothing, and its document is closed and saved at that moment; a file is the same file if either its place or the open document's own id matches, so a file renamed in Files while open does not open a second time; when the name rule refuses a file in the same window, a line says why. And for imports, which no longer block the window: an import can be cancelled, and one that finishes after the person has opened something else in that window does not replace it; the imported map is saved as a new file and a line names it.
- **Reasoning:** The ticket exists so that two documents never save over one file; each correction closes a way that could still happen. The import rule follows from making imports run in the background: the old code could not interrupt an edit because it blocked the window, and the new code must not trade a frozen window for a lost sentence. None of this has run on an iPad; the hand checks on the ticket decide whether it is done.
- **Added 2026-12-24 (pull request 93 as merged):** the open document's own id decides "same file" only when nothing is left at the place the window holds, because a copy made in Files carries the same id and must open beside its original; for encrypted files the salt is compared. Closing a document commits text still being typed instead of dropping it.

### D785 · One rule for names and text in Mermaid export and import (OPN-351, OPN-352, OPN-370)
- **Question:** Three diagram types export to Mermaid, each with its own handling of names Mermaid reserves or cannot read, and each had cases that exported text Mermaid refuses. How are names handled, and what happens to the pieces Mermaid has no place for?
- **Options:** fix each exporter's listed cases; one shared rule asked by flavour. For the pieces: rewrite them into something Mermaid reads, keep them as typed, or report them.
- **Decision:** One shared rule (`MermaidNames`) used by the class, ER and state exporters and importers, and by every later flavour. A column type such as `decimal(10,2)` is exported as typed. A column type or name Mermaid does not read goes in backticks, so the column keeps its keys. A row picked as a primary key exports with `PK`. A subgraph in an ER import is reported and its entities kept; a relationship to a subgraph is reported and not imported. Text on a `[*]` is reported, not kept. Known limits that do not round-trip are listed in the plan and on the tickets rather than reported line by line.
- **Reasoning:** A new flavour cannot forget a case the others already know. Each choice keeps what the person typed where Mermaid can carry it and says so where it cannot. The Swift exporter's own output for 300 seeded awkward names per flavour was accepted by Mermaid 11 and 13.

### D786 · Recovery snapshots written before a password was set, and snapshots when the password changes (OPN-357)
- **Question:** Setting a password leaves earlier recovery snapshots on disk in plain text. And once snapshots are sealed with the document key, changing or removing the password leaves the sealed ones unopenable.
- **Options:** seal the old snapshots in place; delete them and tell the person. For a changed password: leave old snapshots unopenable; re-seal them.
- **Decision:** Seal in place when a password is set. When the password is changed, every sealed snapshot is sealed again with the new key; when it is removed, they are written back in plain form, like the document. Each file keeps its old form until the new one is safely written, and a snapshot that cannot be converted is kept, set aside, and named in a line, never deleted.
- **Reasoning:** Nothing the person might want back is lost, and it follows D730: for an encrypted document nothing derived from its content stays in plain text. Snapshots exist for the day something went wrong; a password change must not quietly empty them.

### D787 · Set Password on a single-file (.nexusjson) document (OPN-355)
- **Question:** Set Password on a `.nexusjson` document stores a password and leaves the file in plain text. What should it do?
- **Options:** refuse with a sentence; offer to convert to a package; invent a sealed single-file format.
- **Decision:** Refuse, with a sentence that says why and what to do instead (save it as an OpenNexus document, `.nexus`, then set the password). The same refusal applies to Save As `.nexusjson` from an encrypted document. A `.nexusjson` file that already carries a password from the old behaviour opens with a line saying it is not encrypted; it is not rewritten on opening.
- **Reasoning:** The single-file form exists to be read by people, scripts and version control (D760 keeps its chats plain for the same reason); a sealed variant would be a third format to maintain. A lock that does not lock is worse than no lock, so the app must not show one. Converting automatically would move the person's file without being asked.

### D788 · Sealed side files must stay openable after the password changes somewhere else (OPN-356, OPN-365, OPN-348; corrects D757 and D769)
- **Question:** The security review of pull request 96 found that sealing the AI chats kept on a device can destroy them in ordinary use: the password is changed on the iPad; the Mac opens the document, cannot open its chats file, treats it as empty, sets the real one aside once, and a later change overwrites the set-aside file. A Finder copy of a document shares the original's chats file, so changing or removing the copy's password re-seals or even un-seals the original's chats. And the files D757 and D769 "keep" after a password change usually cannot be opened later, because the salt needed to derive the old key was in the document that has since been rewritten.
- **Options:** go back to plain chat files; keep sealing and accept the loss as a limit; fix the format and the rules now, while the bound format is new.
- **Decision:** Fix it now, in pull request 96, for every sealed side file (session replica, bases, session record, chats, snapshots). (1) The file's authenticated header carries the salt and iteration count its key was derived with, so the old password, or the one remembered for that salt, opens it at any later time. (2) A file that cannot be opened is never treated as empty: it is set aside, several are kept (the latest five of each kind, as D769), and an empty list never takes the place of a set-aside file. (3) Before setting a file aside, the app tries the password it remembers for that file's salt and, if that opens it, seals the contents again with the current key. (4) A copy of a document never changes the original's files: side files belong to a document id together with its key, so a copy whose password is changed or removed gets its own. (5) A change of password saves the document first and converts side files afterwards; each keeps its old form until the new one is written.
- **Reasoning:** Sealing chats was meant to protect them, not to make losing them easy; one person with a Mac and an iPad changes a password on one device as a matter of course. The header is the only place the old salt can survive, and the format changes in this pull request anyway, so this is the cheapest moment there will ever be. Going back to plain files would break D730's promise.

### D789 · How a diagram type registers its card drawing and its Mermaid flavour (OPN-353; builds D776)
- **Question:** D776 asked for the two shared switches to go. How does a type supply its Home card drawing and its Mermaid flavour, and what proves the gate?
- **Options:** Swift code registered beside the type for both; data in the type's package where a drawing can be data.
- **Decision:** A card's drawing is strokes written in the type's `type.json` (`thumbnailLines`); the old named drawings stay available for borrowing by packs and fixtures. A Mermaid flavour is registered beside its own exporter code. A test scans every `switch` in `Sources/` and fails if a case names a diagram type, a flavour or a card drawing; switches that only share a word are listed by name with a reason, and a stale entry fails too. A flow the type refuses is still added, with a toast saying why. Only the state machine's Connect offers its own source for now. Declined: translating text that is written into documents ("Entities", an imported "Start"), and putting kind categories in the catalog. Five tests that pinned complete lists of types now pin the lists they are about and leave the complete list to the kit inventory.
- **Reasoning:** Every existing drawing fits a handful of strokes, so a new type needs no code and no list entry for it; writing Mermaid is code, so it cannot be data. The scan turns the epic's exit gate into something CI enforces. Refusing to add a flow would stop a person who means to change its kind next. Text written into a document is compared with what is there on export, so translating it would break round trips.

### D790 · The app never opens a sealed file with a remembered password on its own (OPN-356, OPN-357, OPN-365; withdraws part 3 of D788)
- **Question:** D788 (3) had the app try the password it remembers for a file's salt and convert the file to the current key. The second security review of pull request 96 showed that this step can be turned against the person: a planted header naming another document's salt makes a plain document fetch that document's remembered password and write its content out in plain; replacing an encrypted package with a plain one of the same id does the same to its chats and snapshots; and with no attacker at all, removing the password of a Finder copy wrote the still-encrypted original's snapshots in plain.
- **Options:** keep the step and fence it (only documents that have a password now, only files whose header names that document); remove the step.
- **Decision:** Remove it. (a) The app never tries a remembered password on a side file by itself. A file it cannot open with the document's current key is set aside and kept; opening it later is something the person does on purpose, typing the old password (OPN-366). (b) Nothing sealed is written in plain except by Remove Password on that same document, and then only files whose authenticated header names that document and its key; a plain document never causes a sealed file to be read. (c) A known copy that changes its password takes sealed copies of its side files under its own id and new key; a known copy that removes its password takes nothing along, and never writes into the original's files. (d) A plain side file with no known owner may be sealed for the first document that is given a password; never the reverse. (e) Whenever files are kept but not shown, a line in the window says so, and set-aside snapshots do not age out by time: the latest five are kept. (f) Locking a document before a new password's save has landed leaves no plain side files.
- **Reasoning:** A convenience that decrypts on the app's own initiative is a decryption oracle for anyone who can write to the disk; fencing it leaves the oracle in place and relies on every fence holding. Without it the worst case is a file the person must open by hand with a password they know, which loses nothing. My D788 (3) was the mistake; the rest of D788 stands.

### D791 · Details of the router's first two slices (OPN-203, OPN-204; under D777)
- **Question:** Building RankRouter, the engineer had to settle details the design left open.
- **Options:** as proposed, or otherwise.
- **Decision:** As proposed: several self-loops on one node nest within 22 pt of it; the lane bands of a swimlane extend 8 pt past lines that loop round the graph's ends; coordinates are `Int` half-points rather than `Int32`; the order of links is part of the input (the determinism test shuffles nodes and dictionary order, not links). The 10 ms ceiling stands: the first version missed it at 11.17 ms and was made faster (6.07 ms on the CI Mac, debug build, 1,000 nodes and 1,200 edges), with routes identical on 12,000 random graphs.
- **Reasoning:** None changes what a person sees yet (nothing draws routes until the next slice), and each is the simplest reading of the design. Link order is document order, which is stable, so making it input costs nothing and keeps the router a pure function.

### D863 · Removing a password never unseals files from disk (OPN-357, OPN-356, OPN-365; replaces the "removed" half of D786 and the exception in D790 (b))
- **Question:** The third security review of pull request 96 found two more ways sealed content reaches disk in plain with no attacker involved. Both come from the same pair of facts: copies of a document made in Finder share its id and therefore its side-file folders, and Remove Password converted the sealed files it found there to plain. So removing the password of one file unsealed the snapshots or session files of another that is still encrypted. Each fix so far added a rule for telling an owner from a copy, and each review found a case the rule missed.
- **Options:** keep converting and add more ownership rules (own ids for known copies before any write; exact recorded path when unsealing); stop converting files from disk at all.
- **Decision:** Stop. Remove Password never opens a sealed side file in order to write it in plain. It writes what the open window itself holds (the chats shown in it, the session's current state) into new plain files, whose names can never be those of sealed files; every sealed file already on disk stays sealed and kept, and the window says once, for each new set of such files, that earlier snapshots or chats are kept under the old password (they can be brought back with OPN-366). Setting or changing a password still seals: plain files are sealed for the document that is given a password, and a change seals again with the new key. No decision about unsealing depends on telling an owner from a copy any more.
- **Reasoning:** With this, "nothing sealed is ever written in plain" holds with no exceptions and without relying on a heuristic about which file is the original. The cost is small and visible: after removing a password, earlier recovery snapshots are not listed until the person brings them back with the password they just had. Three rounds showed that every ownership rule has an edge; a rule with no edge is worth that cost. Finder copies sharing an id remains a fault of its own and gets its own ticket.

### D864 · A network diagram's Mermaid form (OPN-142, OPN-202)
- **Question:** The tickets say a network diagram exports to and imports from "Mermaid" without saying which Mermaid diagram.
- **Options:** A, a `network` flavour that writes a Mermaid flowchart: undirected links (`---`, `===`, `-.-`), nested subgraphs for subnets and zones, labels; no icons. B, `architecture-beta`: icons and groups, but no dotted or thick links and no router, switch or firewall icon. C, the plain flowchart export the type has as a placeholder.
- **Decision:** A. Also accepted as proposed: a link has no direction, and typing a link kind's name as its label sets the kind; `/subnet` and `/zone` wrap the selection, and `/zone` replaces the free-standing Zone in this type's slash menu; the draw.io changes apply only to types whose links have no arrows.
- **Reasoning:** A flowchart is Mermaid's stable, universally rendered form and carries everything the type stores except the device pictures: link kinds map onto its three line styles and subnets onto subgraphs, so a round trip keeps the structure. `architecture-beta` is still marked beta, cannot express the link kinds, and has none of the icons that would be its reason. C loses subnets and invents arrows. An `architecture-beta` export can be added as a second flavour later without changing files.

### D865 · Which lines are routed on a routed type, and how loops are drawn (OPN-204; under D778; replaces the loop nesting in D791)
- **Question:** With routing drawn (pull request 102), every line on a class, ER or state diagram whose style is Elbow or Curved is routed at right angles. The state type's lines are stored as Curved, so the format panel says Curved over a right-angled line, and choosing Curved does nothing visible. And the router and the scene each had a way to draw a line from a node to itself.
- **Options:** leave it; route only lines whose style is Elbow and make Elbow the state type's default; hide the line-style tiles on routed types.
- **Decision:** On a routed type, a line is routed when its style is Elbow (or one of the flowchart's flow styles), or when it has no style of its own, in which case the type's default, Elbow, applies. A line the person sets to Straight, Zigzag or Curved is drawn that way, unrouted. The state type's default becomes Elbow. A line from a node to itself is the scene's curved loop on every type; the router draws none and leaves the scene room for it.
- **Reasoning:** The panel must say what is drawn, and a person who wants one curved line on a routed diagram should be able to have it. State diagrams stored in the last day with Curved lines will draw as arcs until Reset Style; the type is unreleased and has one user. One way to draw a loop means unrouted types and routed types look the same, and the curve has room for a label.

### D875 · Running the iPad hosted tests in CI (OPN-290)
- **Question:** The iPad and iPhone hosted tests were built but never run in CI, because a run in December held the one CI Mac for 18 minutes. What runs, when, and within what limits?
- **Options:** run them only when iPad code changes; run them on every iOS build; keep building only.
- **Decision:** They run on every iOS build, in a simulator CI keeps for itself ("OpenNexus CI iPad", created on the CI Mac): 53 tests in about 47 seconds. Limits: 60 seconds without progress fails the step, 6 minutes for the script, 9 minutes for the step, and results are reported per test even when a test stalls or crashes. Missed timing budgets warn (D754). The UI tests stay out until the CI Mac has Automation permission (OPN-82), and `LiveTests` stays out because it needs Docker. The step is merged together with the fix for the one test it found failing, so that it does not turn every pull request red.
- **Reasoning:** What stalled in December was the UI tests and Xcode gathering diagnostics afterwards, not the hosted tests. At under a minute they cost less than the build they follow, and they also exercise the shared modules on iOS. Their first run found a likely loss of typed text on closing a map on the iPad, in code merged the same day: that is what running them is for.

### D876 · Two files with one document id (OPN-387)
- **Question:** A copy of a document made in Finder, an exported and reopened file, a second Git worktree or a conflict file opened directly all carry the original's id, and the app keys chats, snapshots, session files and remembered passwords by that id. What does the app do with the second file?
- **Options:** A, the second file gets an id of its own; B, no file changes and this device keeps a list of which place uses which side files; C, a random value is added beside the id in the saved format.
- **Decision:** A, with the place rule, as designed in `docs/plans/0.5-shared-ids-design.md`. A file that opens with an id noted at another file that still exists gets a new id in memory and shows the chats and snapshots it can open; nothing is written by opening. Just before its first save, those are copied under the new id and the file is saved with it. Duplicate, Save As and a snapshot opened as a copy get a new id at once. If a file's id changed elsewhere but this device has notes for the same place, what was kept under the old id is copied to the new one (the place rule); a session is never moved that way: the app asks (D877). The app notes a document's place when it opens, with a bookmark, so a rename or move while closed is followed. A copy takes chats and snapshots when the app had to guess which file is the original, and chats only for Duplicate and Save As. In a sync library the file at the place the library knows keeps its id. If a session's recorded file cannot be found and a file with its id opens, the app asks before joining. One changed line in a second Git worktree's manifest is accepted and documented. Encrypted copies in a sync library get a ticket of their own.
- **Reasoning:** The file itself then carries the answer, on every device and after any move, with no list to keep for ever and nothing added to the format. Four security reviews kept finding cases where guessing the original went wrong; here a wrong guess costs a spare copy of chats and snapshots, never a loss, and the one thing that cannot be copied, a live session, is asked about. B is the choice for someone who needs files never to change because of where they were opened; with one user and no release pending, the Git line is a small price.

### D877 · A document that had a password and now has none, in a live session (OPN-378)
- **Question:** Someone who can write to the disk swaps a closed encrypted document for a plain one with the same id. It opens without a password, rejoins its session and writes the session's content in plain. What should happen?
- **Options:** A, ask before rejoining; B, refuse to rejoin until the document has a password again; C, remember every document that ever had a password and ask on any opening without one.
- **Decision:** A. Before anything is read from, sent to or written for the session, if the document has no password and any of its session files is recorded as bound or a sealed one is on disk, a sheet says the document had a password and now does not, with three answers: Decide Later (the default, also for Escape and closing: not in the session, asked again next time), Make It a Separate Document (a new id; the session and its sealed files stay for the real file), and Rejoin Without a Password (recorded as unbound, then rejoins; sealed files stay sealed, and the sheet says if they hold edits never sent). Until answered the app does not connect, write a session file, drop the record or change the session's noted file; reading, editing and saving the document itself are allowed. Removing a password in the app clears the record, in and out of a session, so an honest removal is not asked about. A Keychain that cannot be read means no rejoin, with a line saying so, for plain documents too. The place rule of D876 asks this same question. Option C is a ticket for later.
- **Reasoning:** The record of "these files are sealed" is in the Keychain, where someone who can only write the disk cannot reach, so the app can tell a swap from an ordinary plain document. Refusing outright is wrong for the honest cases (the password removed on another device, a backup restored) and would strand unsent edits. A default that does nothing protects a person who clicks without reading.

### D878 · In doubt, locked: when a session's AI lock state counts as known (OPN-334; under D741)
- **Question:** The security review of pull request 109 found five ways a participant ends with an unlocked copy of a document that was locked in the session: a lock not yet acknowledged is discarded when the session is ended or left; a lost replica, a session that cannot be resumed (live co-editing off, Keychain unreadable, record deleted), or a relay that rolls back, skips or sends unreadable entries all count as "up to date, not locked"; and a lock that arrives while the window is sealed by its password lives only in memory. And the plan asks who may unlock during a session.
- **Options:** fix the five one by one; give the lock a third state, unknown, that counts as locked, and define once when the state is known.
- **Decision:** The second. A document that is or has been in a live session has one of three lock states: locked, not locked, unknown; unknown counts as locked everywhere the lock is consulted. The state is known only when this device holds the session's entries in order, without a gap, through the point the relay says is current, or a record that the session ended with that being true. Anything else is unknown: session files missing, unreadable or set aside; a session that cannot be resumed for any reason; a sequence that goes backwards, has a gap, or holds an entry that cannot be read. A lock is never discarded unsent: ending or leaving a session keeps an unacknowledged lock and sends it when next connected, and says so. A lock learned in any state, including while the window is sealed, is written at once where it survives quitting, and the document is saved before the session is forgotten. A canvas saved out as a new document while the state is unknown is locked. Nobody can unlock during a session. After it, the holder of a copy removes the lock, or an "unknown" one, the same deliberate way as any lock, and the document says why it was locked. Accepted and written down: a relay that withholds the newest entries without leaving a gap cannot be detected by a client.
- **Reasoning:** Each of the five is the same mistake: treating "I could not find out" as "not locked". The lock is the owner's promise, so not knowing must keep the promise. The cost is a document that is sometimes locked when it need not be, which the person can see and undo; the alternative is a document that is unlocked when it must not be, which nobody sees. Three rounds on the sealed-files work showed that a single rule with no exceptions is cheaper than a list of cases.

### D879 · C4 levels: one type or three, and how a system opens into its containers (OPN-141, OPN-197)
- **Question:** C4 has context, container and component diagrams. Are they one diagram type or three, is the level stored, and how does a person go from a system to its containers?
- **Options:** A, one type holding the kinds of all three levels, no stored level; drilling added later as linked canvases, using the level links the DFD type already stores. B, one type with a stored level. C, three types.
- **Decision:** A. Also as proposed: a relationship that ends on a boundary is exported to Mermaid as a comment that OpenNexus reads back, because Mermaid 11 draws nothing of a diagram that contains one.
- **Reasoning:** People mix levels on one canvas in practice (a container diagram shows the people and external systems of its context), and Mermaid's own C4 diagrams differ only in their header. One type means one package, one set of keys to learn and nothing added to the file. A stored level would be a property with no behaviour until drilling exists, and three types would triple every list for no gain. Drilling reuses a link kind the app already has, so it can come later without changing files.

### D880 · Details of the vanished-password question and of new ids for known copies (OPN-378, OPN-387; under D876, D877)
- **Question:** Building the first slices, the engineer proposed three details, and the security review added corrections.
- **Options:** as proposed; as proposed with the review's corrections.
- **Decision:** With corrections. Save As during a live session keeps the id and the session for the file being saved (a departure from D876's "at once" for this one case; the second-file rule of the later slice covers what is left behind). Collaborate… shows the question instead of starting another session, also when the bound record is missing but sealed session files are there. If the person sets a password while the question is unanswered, the question is still shown at the next opening before anything rejoins; a password does not answer it. An answer applies only to the file it was asked about: if that window has since become another file (Save As), the answer does nothing and the question is asked again for the right file. A window that was locked and reverts to a plain version forgets the locked bytes it held, so later saves write what is on screen. A record's noted path is never trusted on its own to decide whose versions a removal clears.
- **Reasoning:** The question exists because the app cannot tell an attack from an honest change; anything that lets it be skipped, or answered for a different file, brings back the silent path. The revert fault is older than this work, but the new answers rest on it and it loses edits, so it is fixed here rather than filed.

### D881 · Labels and touch on routed diagrams: details from the review of slices S4 and S5 (OPN-146, OPN-145; under D777, D780)
- **Question:** The review of pull request 110 found that the new placement of a loop's label also moved labels on types that are not routed, that a finger's 22-point reach grows without limit as the canvas is zoomed out, that a folded entity hides the lines to its columns, and that the count of labels lying over lines was not tied to the cause the plan gave.
- **Options:** for each: leave, or correct in the same pull request.
- **Decision:** Correct. The new loop-label placement applies to routed types only; no pixel of an unrouted type changes in this slice, and Start, Middle and End stay three different places on a loop. On touch, a line is taken within 22 points on screen but never more than 22 points on the canvas, and a double tap (which adds a topic) is taken by a line only when it is on the line itself. A relationship to a column of a folded entity is drawn to the entity. The class diagram's Mermaid export reports a member end it moves to the class, as the ER export does for columns. On a diagram that flows down, a label may go in any gap its line crosses. The tests state the real ceilings, count labels over a loop's curve, and report which overlaps come from a gap at its widest. A relationship between two rows of one box is drawn as that box's loop; a line to a class member is drawn to its row and still marked as refused; lines keep 4 and 6 points from the outline.
- **Reasoning:** "Existing types do not change until their own slice" (D778) is a promise about every pixel, so even an arguably better loop label waits for it. A finger's reach is a fact about the hand, not about the zoom. The ticket's words are "no label over another edge"; where that cannot be met the test should say how often and why, not allow a loose margin.

### D882 · Text being typed is never dropped: details (OPN-382, OPN-394, OPN-373, OPN-374, OPN-354; under D782, D784)
- **Question:** Pull request 112 proposed five choices, and its review found two ordinary cases where typed text is still lost and several smaller gaps.
- **Options:** as proposed; as proposed with the review's corrections.
- **Decision:** With corrections. Accepted: text whose topic was removed is kept on a card with a Copy button; the live-session ping is every 15 seconds with 10 seconds to answer; a file that arrives late opens only if the map it would replace has been closed; Merge shows no report when every source is an OpenNexus document; the Mac uses the iPad's tertiary greys. Corrected: a change arriving from elsewhere (another device through iCloud, a merge, a conflict copy) never moves a person who is typing to another canvas: the text is committed first, or the person is left where they are. When a folded copy comes back, or any topic being typed in is restored, the editor reopens with the caret where it was, so the next letter continues the text instead of replacing it. While a kept-text card is showing, letters typed go to nothing on the canvas. A card still showing when the window closes puts its text into the document as a new topic on the canvas in view, so it is saved with the document. Locking a document commits typing first and clears kept cards from view; typing counts as activity for the idle lock. A skipped slide's title meets the same contrast as other tertiary text.
- **Reasoning:** The rule is one sentence: nothing a person typed disappears, and nothing replaces what they are looking at. Each correction is that rule applied to a case the first version missed; the two blocking ones happen with nothing more than a Mac and an iPad on the same document.

### D883 · Mermaid and paste details from the interchange follow-ups (OPN-399, OPN-397, OPN-383, OPN-393, OPN-388)
- **Question:** Pull request 113 proposed five choices and left one question open; its review found that pasted words can become empty diagrams, and that the proposed fix for quoted text in C4 names depends on a quirk of two Mermaid versions.
- **Options:** as proposed; as proposed with the review's corrections.
- **Decision:** With corrections. Quoted text and other coded characters in a C4 element's name are written as plain character codes, without the `</b>` ending: that draws correctly in Mermaid 10.9 to 11.16 and in 13, and shows the raw code in 11.17 to 12, which is recorded as a known limit. Pasted text is a Mermaid diagram only when its first word is exactly one of the registered flavours' header words, and text that parses to an empty diagram is pasted as text. Accepted as proposed: the `openNexus-line` tag for a line with no arrowheads; `Rel_Back` so that two relationships the same way are both drawn; the title kept apart and unlinked boundaries kept on every type whose root is a title; `graph` needing a direction. While a name is being edited, the slash menu hides the boundary, summary, callout and zone items. A pasted fragment that lists a topic twice gives one copy.
- **Reasoning:** A form that draws wrongly in more released versions than it fixes is not a fix, and one that relies on a renderer dropping a stray tag can break without notice. Turning a file name or a line of YAML into an empty diagram loses the person's text silently, which is worse than not recognising a diagram. Menu items that do nothing while editing are a false promise.

### D884 · The lock in a session: details from building D878 (OPN-334)
- **Question:** The engineer proposed four details, and the second security review found one remaining hole and asked for one sentence about older builds.
- **Options:** as proposed; as proposed with the review's corrections.
- **Decision:** With corrections. Accepted: whether a document is or has been in a session is one word in the Keychain, and an unreadable Keychain counts as locked; the reason a document is locked is stored in the file with the lock (`ai.localOnlyReason`), so the document can say why after reopening; a lock that is only in doubt is not written into the file while the session may still go on, because rejoining would then lock everyone; ending or leaving with an unsent lock keeps the window in the session until the lock is sent. Corrected: "has been in this session" is a flag written when the relay first welcomes the device and never derived from the sequence number, so a relay that rolls back or leaves a gap cannot make a participant look as if they were never in the session. Unlocking a sealed window after the session ended keeps the remembered lock until the file has been saved; starting a new session over one that was not resumed keeps its unsent lock. Recorded for older builds: a build from before this change cannot join, and a copy it already holds from an earlier session is not reached by a later lock; that copy is as it was when that build last took part.
- **Reasoning:** The sequence number is what the relay tells the client, so it cannot be the evidence that the client was ever there; a flag the client wrote itself is. The file must carry the reason, or a document locked by someone else's choice looks locked for no reason a week later. A person who cannot leave because the relay never returns is a real cost of "never discard a lock unsent", accepted here and given a ticket.

### D885 · What CI does when the Mac's text recogniser fails part-way (OPN-361; builds the extension recorded under D752)
- **Question:** The real-Vision tests pass their probe, some pass, then the recogniser fails in the middle of the step and an unrelated pull request goes red. The logs of 46 Vision steps and 13 iPad runs show no pattern by test, count or time; once a process breaks it stays broken, and the next process can be fine.
- **Options:** leave the step red; skip all remaining tests on the first recogniser error; run the failed test once more in a new process that probes first.
- **Decision:** The third. A test that fails with the recogniser's own error runs once more in a new process, which probes first. If the probe fails, that test and those still waiting are skipped by name with a warning and the step stays green. If the probe passes, the second run decides; a second recogniser failure triggers one more probe: red if Vision answers, skipped if not. A wrong reading is red at once. No test may pass on the fast recogniser's reading where it claims the accurate one. The same on the iPad's hosted tests. The cause on the CI Mac is not found and stays open on the ticket.
- **Reasoning:** A second run in a fresh process is not retrying around a product fault: a product fault gives a wrong reading or fails again with a working recogniser, and both stay red. What it removes is a red step caused by the machine. Each such second run is a named warning, so a change that breaks the recogniser only now and then would still be seen.

### D886 · Lines that cross boundaries they do not belong to (OPN-400)
- **Question:** On diagrams with boundaries (C4, network), lines run through boundaries they have nothing to do with, and in 214 of 300 random C4 diagrams the layout itself is already wrong: outside topics sit inside a boundary, or boundaries overlap.
- **Options:** treat boundaries as obstacles in the router only; give boundaries channels of their own; group topics by boundary in the layout, so each boundary gets its own band across the ranks it spans.
- **Decision:** Group by boundary in the layout first, then boundaries as obstacles in the router, as two pull requests. A test counts lines crossing a foreign boundary on the samples and starters; two outside topics on either side of a boundary in the same ranks may still need a crossing, and those are counted, not hidden.
- **Reasoning:** The router cannot find a way round a boundary that has outside topics inside it; the layout has to keep them out first. Grouping moves topics on existing diagrams that have boundaries, which is a change of appearance to be shown in a before/after sheet per type (D778).

### D887 · What the consent text names, and a local server whose models cannot be listed (OPN-171, OPN-125; under D739, D753)
- **Question:** The consent text (version 1) does not name everything a request carries: a question in the AI panel also carries the chat's last six messages, and every request carries to-do states. And how does the provider chooser show a local server whose model listing cannot be read (which D753 treats as cloud)?
- **Options:** keep version 1; name them, as version 2; stop sending earlier messages off the device. For the chooser: an ordinary cloud row; a cloud row that also shows the existing "couldn't check" line; not choosable.
- **Decision:** Version 2 of the consent text names the earlier messages of the chat and the to-do states, and it is in place before a cloud provider is reachable in any build that is merged to main; consent given to version 1 does not carry over. The chooser shows the row as a cloud provider together with the "couldn't check where this model runs" line.
- **Reasoning:** Consent is to what is actually sent; a text that leaves something out is not consent to it. Dropping the earlier messages would make cloud answers worse for no gain once the person has agreed. A row that silently changes kind would be puzzling; the line that explains it already exists.

### D888 · "Make It a Separate Document" when the session's AI lock is in doubt (OPN-378, OPN-334; under D877, D878)
- **Question:** A document that had a password and now has none is made a separate document. Its session's AI lock state cannot be known from the file. Is the new document locked?
- **Options:** the file's own lock decides; in doubt, locked.
- **Decision:** In doubt, locked: the separate document starts locked when the session it came from was locked or its state unknown, with the line that says why, and the person lifts it the usual way.
- **Reasoning:** D878's rule for anything saved out of a document whose lock state is unknown. The file's own flag is exactly what someone who replaced the file controls.

### D889 · A session's file replaced while the old one is in the Trash or deleted (OPN-387; under D877)
- **Question:** D877 asks before rejoining when a session's file has been replaced and the old file is still kept. The security reviewer wanted the question also when the old file is in the Trash; the engineer had built it without one.
- **Options:** ask whenever the file was replaced; ask only when the old file is still a live second copy; never ask.
- **Decision:** No question when the old file is in the Trash or deleted: the file in its place is the session's, and what was edited elsewhere is merged in. The question stays when the old file is still a live file somewhere else. A plain file replacing an encrypted one still gets the password question wherever the old file is. A test pins both the Trash and the deleted case.
- **Reasoning:** A trashed or deleted file is not a second live copy, so there is nothing for the person to choose between; a question there would only train people to click through the one that matters. The engineer checked the Trash case for a leak and found none: a plain file replacing a plain one can do no more than editing that file in place, and the encrypted case keeps its own gate.

### D890 · What "1,000 nodes" means for the routing bar on entity diagrams (OPN-147; bar M10)
- **Question:** The routing bar is M10's "layout reflow, 1,000 nodes, under 50 ms". The engineer measured 1,000 entities without columns (37 to 44 ms for the three routed types). With four columns each that canvas has 5,001 topics and a rename takes 161.5 ms. Which shape is the bar?
- **Options:** 1,000 boxes whatever is inside them; 1,000 topics counting rows; both.
- **Decision:** The bar counts topics, rows included, as M10 says nodes. The gated entity measurement must look like a real entity diagram: about 200 entities with four columns each and relationships ending on rows (about 1,000 topics), under the same 50 ms. The 1,000-entities-without-columns case stays gated as it is. The 5,001-topic case is printed by the test and not gated; a 5,000-topic reflow bar would be a new bar and a ticket of its own.
- **Reasoning:** An entity diagram without columns is not what people draw, and lines ending on rows are the expensive part of routing, so a bar measured without them would say little. Holding 5,001 topics to a 1,000-node bar would be moving the bar without saying so.

### D891 · Two different AI chats with the same id, one in the file and one kept on this Mac (OPN-407)
- **Question:** Every device numbers its chats from `chat1`, so a chat in the file and a different chat kept on this Mac often share an id. Messages carry no time, so "the later one" cannot be told. What does merging by id do then?
- **Options:** the file's chat wins; the Mac's chat wins; keep both.
- **Decision:** Keep both. A chat that is the same conversation continued on one side appears once, at its longest. Two different chats with one id are both kept: the one kept on this Mac gets a new id, and a number after its title if the title is taken ("New chat 2"). Opening a document writes nothing.
- **Reasoning:** Either "wins" rule is the loss OPN-407 is about, only smaller. A spare chat with a number in its title costs the person a glance; a lost conversation cannot be got back.

### D892 · A 0.4 snapshot that does not say which password sealed it (OPN-387, slice 7)
- **Question:** Forgetting a remembered password now looks at every document that may still need it. A snapshot written by 0.4 does not name its password. Does such a snapshot keep passwords remembered?
- **Options:** any such snapshot keeps every remembered password of its document's place; count only what can be shown to need the password.
- **Decision:** The first: while a snapshot that names no password exists, the passwords it might need stay remembered.
- **Reasoning:** A password forgotten while something sealed with it remains cannot be recovered, and the snapshot with it. The cost is that a password stays in the Keychain longer than strictly needed, on the person's own Mac, behind the Keychain's own protection.

### D893 · The recorded session file is gone, but the sync library knows this file (OPN-387, slice 6; under D876)
- **Question:** Slice 6 asks before a file joins a session whose recorded file is not found. If the file being opened is at the place the sync library knows for that document, is it asked about?
- **Options:** ask anyway; do not ask.
- **Decision:** Do not ask: the file at the place the library knows is the document, as D876 already says for ids.
- **Reasoning:** The library's record is independent evidence of which file is the document, which is exactly what the question is asked to establish. Asking there would put a security question in front of people every time a library moves a file.
- **Amended the same day after the security review of pull request 119 (its F1):** the library learns ids from the files put into it, so anyone who can write to the library could add a file carrying a session's id; if the session's own file is not found, opening the added one would join unasked. The library's word counts only when the session's recorded file was itself in that library. Otherwise the question is asked.

### D894 · A bad starter in a type package, now that starters are read on demand (OPN-323; under D746)
- **Question:** Starters are now read when first asked for. Before, one bad starter kept its whole type from loading. What happens to a bad starter now?
- **Options:** the type is dropped as before, found at first use; the bad starter is left out and the type stays; the bad starter is shown and fails when opened.
- **Decision:** The bad starter is left out, the type stays, and the problem is said on first use. Built-in packages are still read whole in tests, where the three checks fail a bad one, so a bad built-in starter cannot ship.
- **Reasoning:** A type that vanishes at first use, after the picker has shown it, is worse than one starter missing. For built-ins the tests are the gate; for an installed package the person is told which starter is wrong and keeps the rest.

### D895 · The starters of the five new types as drawn (OPN-143)
- **Question:** The contact sheet of the fifteen starters shows three things to settle: each state machine has one plain crossing of two lines; "Paid" in the class starter is indented because of a row-alignment bug; one entity starter writes a key as "FK, PK" where the others say "PK, FK", to get past the rule against repeated topic text.
- **Options:** accept each as drawn; simplify or reword the starters; change the rule.
- **Decision:** The crossings are accepted: the epic's gate is that lines do not cross nodes or overlap labels, and none does. "Paid" stays and the alignment bug gets a ticket to fix before 0.6 is released, since rewording would only hide it. The "FK, PK" workaround is not accepted: rows inside a box (columns, members) are exempt from the repeated-text rule, and the starter says "PK, FK" like the others.
- **Narrowed the same day after the review of pull request 120:** exempting every row would let through a column repeated inside one table, or a row with the same text as a box that a line could end on. The rule becomes: a row's text is unique within its box, and any text that a relationship, a detail or a boundary refers to is unique in the whole document. Rows in different boxes may repeat.
- **Reasoning:** I looked at the sheet: class, entity, network and C4 starters read well and their lines keep clear of boxes and labels. Real schemas repeat column names across tables, so the rule was wrong for rows, and a starter is what people copy from. State machines come out about five times wider than tall and small on a card; that is a layout matter with a ticket of its own, not a reason to hold the starters.

### D896 · Chats kept on this Mac when the setting later becomes "In the document" (OPN-407; under D109)
- **Question:** "Keep AI chats" was "This Mac" when some chats were made; the setting is now "In the document". Merging by id (D891) as first built wrote those older chats into a file that already held chats at the next save, so a file returned by a colleague and sent back would carry them. The released app never did that for a file that holds chats; it does move kept chats into a file that holds none.
- **Options:** (a) merge them into the file silently, as first built; (b) show them in the window, keep them out of the file, and offer one action to move them into the document; (c) ask at the save.
- **Decision:** (b), for a file that already holds chats: the older chats are shown, stay on this Mac, and a line with an action moves them into the document when the person chooses. A kept chat that is continued in the window is saved back to this Mac, not into the file. For a file that holds no chats the released behaviour stays as it is in this pull request; making the two cases the same is a ticket for the maintainer, because it changes what the released app does.
- **Reasoning:** The person chose "This Mac" when those chats were written, and a file that has left the Mac cannot be called back, so an undo after the save comes too late. The security reviewer called (a) blocking because it widens what leaves the Mac compared with the released app. A question at every save would be clicked through; a line that stays until acted on is seen when it matters.

### D897 · Is the routing bar met? (OPN-147; bar M10; under D754 and D890)
- **Question:** With every one of the 1,200 lines labelled, as the design says, a rename on a 1,000-topic canvas measured 46.6 ms for classes, 44.7 for entities without columns, 35.6 for the D890 case (200 entities with four columns and 240 lines ending on rows) and 53.5 ms for states, against 50 ms. The same run's second sample timed the states rename at 42.8 ms. The Mac's load average was between 30 and 110 while it ran.
- **Options:** call the bar missed and hold the slice until states are faster; call it met and record the thin margin; raise the limit.
- **Decision:** Met, with the limit unchanged. The states miss is a timing result on a loaded machine, judged under D754: full CI warns on it and does not fail. 240 lines for the D890 case is confirmed (1.2 per entity, the design's own ratio). The thin margin is a ticket: of each rename about 5 ms is routing and 3 ms layout; the rest is building the scene for these types, and that is where headroom has to be won back, measured on a Mac that is not loaded.
- **Reasoning:** The ticket asks that routing stay inside the existing bar, and routing costs about a tenth of it. Holding the slice would not make the measurement any more trustworthy while the only Mac is this busy, and raising a limit to pass a noisy sample is how bars stop meaning anything.

### D898 · Two details of pull request 119's fixes (OPN-387 slice 7; OPN-407; under D892 and D896)
- **Question:** (1) A document that had a remembered password and has been deleted cannot be told apart from one whose disk is away. Is its password forgotten? (2) "Add to Document" puts the chats kept on this Mac into the document. Does the copy on this Mac stay?
- **Options:** (1) keep the password remembered; forget it when the file is provably deleted. (2) leave the copy on this Mac; remove it once the save has landed.
- **Decision:** (1) Keep it remembered. (2) Leave the copy; the action is worded "Add to Document", not "Move", and the line reads "Some chats are kept on this Mac, not in the document."
- **Reasoning:** (1) The same as D892: a password forgotten while something sealed with it may still exist cannot be recovered, and "provably deleted" is not something a Mac can know about a disk that is not attached. (2) The file may leave the Mac or be thrown away; the chats the person chose to keep here should not go with it. Merging by id (D891) shows each chat once.

### D899 · The redrawn starters after the review (OPN-143; under D895)
- **Question:** After the review fixes, the login state machine has three line crossings where D895 accepted one per state machine, and the C4 context starter has three boxes (a practice manager, a bank, a hospital lab) that touch a neighbouring system but not the system in scope; the content rule of at least twelve topics is why they are there.
- **Options:** accept both; cut transitions from the login machine; lower the minimum for C4 context starters and remove the three boxes.
- **Decision:** Both are accepted for this pull request. I looked at the redrawn sheet: the login machine's crossings come from its three return lines and none touches a label or a box; the three C4 starters now describe one system with the same people and outside systems. Making the context starter show only the system's direct neighbours, with the minimum lowered for that kind of diagram, goes into a low-priority ticket together with two smaller content points (a laptop in no subnet in the home network; "On hold" with no way to "Cancelled" in the order lifecycle).
- **Reasoning:** A complete login machine with crossings teaches more than a tidy one with missing paths, and the epic's gate is about nodes and labels. The C4 point is about idiom, not correctness, and another round of drawing on the Mac for it is not worth holding fifteen starters.
