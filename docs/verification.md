# Verification rail

| Behaviour | Status | Mac check |
| --- | --- | --- |
| Empty focus lookup paste fallback | MAC-PENDING | First take after reopening and next morning in a chat app, Bullseye off, empty AX focus lookup at start and delivery: same frontmost app pastes exactly once with normal undo. On the Ask Back card, hold right Option then press Esc to resume the original take: its original start PID survives the new recording and full teardown, so empty AX focus with the original chat app still frontmost and Secure Input off pastes once. Switching apps mid-take still parks; Secure Input active still parks; an existing non-text focus still parks; Bullseye captured-target and no-target delivery stay unchanged. |


Repair job `vdmacfix-r1` (checkout base `3f4dfe6`, 2026-12-16): the supplied
`vdkit/mac1/worker-result.txt` and `full-*.txt` establish that the Mac compiled the
app and passed cleanup-offline, text-transform-and-askback, history, selftest, and
onscreen (14/14 pages). They do not establish a passing overall gate.

| Repair | Evidence and remaining Mac check |
| --- | --- |
| F1 tray folder symlink fixture | Stale expectation: `realPath` correctly resolves ancestor symlinks too; canonicalize both fixture targets, including the retarget assertion. Linux tray check passes. MAC-PENDING rerun on `/private/tmp`. |
| F2 notes reveal removal | Stale command count: Recent clipboard deliberately adds command 15. Keep all reveal-absence assertions. MAC-PENDING notes probe rerun. |
| F3 custom C and Shift-H | Stale fixture/source expectation: the custom-chord fixture now performs the product's ownership-aware Recent clipboard upgrade, and also requires Recent clipboard to be unbound. Shift-H still must pass through without firing; the source guard now includes both Recent commands. Linux clippop passes all 25 checks, including fresh/saved custom-C upgrade ownership. MAC-PENDING synthetic-key rerun. |
| F4 capture inventory | Stale inventory: both new panel initializers already register `self` with CaptureExclusion before display. Both are own-registration rows; slice 10's Move hint in `ScreenshotTrayPanel.setMoving` is also an own-registration row, requiring exactly ten registration sites. Round 22 reuses that registered panel for its backing view and canvas, with no additional window or registration site (21 inventory rows unchanged). MAC-PENDING settings-defaults rerun (including same-block registration checks). |
| F5 Dictation tour height | Product layout bug: tighten only Dictation's top/title/body/note gaps, saving 32 pt across its four body paragraphs without changing fonts, features, or eight chord rows. From the Mac's 767/788 pt measurements this yields 735/756 pt natural heights; the existing minimum-height footer fills to 760. MAC-PENDING light/dark render with/without keyboard and ready/grant-first variants. |

Local repair checks: `mkdir -p /tmp/vdtl; HOME=/tmp/vdtl TMPDIR=/tmp/vdtl bash
scripts/linux-check-tray.sh` rc=0; `bash scripts/linux-check-clippop.sh` rc=0.
Swift 6.4.2 `swiftc -parse` rc=0 individually for FeatureTourWindowController,
CaptureExclusionSelfTest, CaptureInventorySelfTest, NotesBullseyeProbe,
SyntheticKeySelfTest, and scripts/linux-check-tray-main.swift. `git diff --check`
passes. These Linux checks do not substitute for Mac runtime verification.
The two pre-existing VDTOUR LEAK1 practice-box failures are untouched. The supplied
render log additionally reports a dark Back-button glow negative-control failure;
that separate row remains unresolved and is not claimed fixed here. The removed
clipboard-models fixture is a kit issue, excluded from this repair.

Run the rail from the repository root:

```sh
./scripts/verify.sh deterministic
./scripts/verify.sh services
./scripts/verify.sh gui
./scripts/verify.sh full
```

| Tier | What it runs | External dependencies |
| --- | --- | --- |
| `deterministic` | Web/native builds; custom-mode, typed-routing, Models & Power storage, provider-neutral transport, synthetic Codex provider, a synthetic/offline Codex isolation selftest (UNVERIFIED-graceful under nested-sandbox denial), history, notes, and notes-HTTP checks; `git diff --check` | Preinstalled `node_modules`; no model, web, mic, live-app, real-note, or real-preference access |
| `services` | Cleanup/email LM Studio tests, the legacy-named `--cloudmode-selftest` Claude subscription smoke, the all-distinct-shipped-pair contained Codex verifier, web-search pipeline, and residency test | LM Studio, Claude subscription CLI/auth, dedicated Codex subscription auth + external containment, installed search helper/network, and `lms` |
| `gui` | Models & Power UI probe, HUD probe/render, and `--mic-probe` | Logged-in GUI/AppKit session and enumerated input devices; no capture |
| `full` | All three tiers, then `git diff --check` and a clean-worktree gate | Everything above |

The services tier records what LM Studio (`lms ps`) and Ollama (`/api/ps`) are holding when it starts:
that is your working set, and the tier never unloads it. After each gate that can load a model, and
before the residency gate, it unloads only the models resident now that were not resident at the start
(`lms unload <identifier>` one at a time, never `--all`; Ollama `keep_alive: 0`), logs each one, and
waits for wired memory to settle, so every gate sees the memory state the tier started with. An app
whose resident set could not be read at the start is left alone.

`build.sh` creates the shipped `build/ViddyDictate.app` plus a sibling verification bundle,
`build/ViddyDictateTests.app`. All selftest/probe manifest flags, including
`--list-selftest-flags`, are answered by the test bundle. The shipped app remains the build/launch
target and owns the Codex runner/smoke helpers used by the rail; the sibling test bundle is never
installed by `install-app-agent.sh`.

One deterministic gate is a host gate. `--codex-bundle-snapshot-host-selftest` installs an ad hoc signed
fixture bundle through the real Codex bundle-snapshot path into a scratch store under the rail's TMPDIR,
using the host `codesign`. On the Mac that is APFS, the filesystem production installs into. Without
`codesign` (Linux, the Boxx) the gate abstains with `[precondition-missing]` and is counted as SKIP, never
PASS. On macOS an abstain from this gate is a failure, so the Mac's deterministic tier cannot skip it.

`--list-selftest-flags` prints the ordered pre-AppKit test/probe manifest with tier tags; the
deterministic rail first requires at least one deterministic entry, then fails its drift check if any
deterministic flag lacks a `verify.sh` gate.

The rail creates a disposable home and temp root under `/private/tmp`. Deterministic and GUI commands use it for `HOME`, CoreFoundation preferences, logs, and outputs. Both bundles produced by the deterministic build are therefore ad-hoc signed verification artifacts; a live deployment must still use the normal `./build.sh` signing environment. Services retain the caller's real `HOME` only so existing Claude subscription and LM Studio tooling remain discoverable, while CoreFoundation preferences and app data stay isolated. The two Codex gates that would write the live Codex store use the scratch home unless `VD_ALLOW_LIVE_CODEX_STORE=1` (see below).

`build-web.sh` normally installs dependencies when `node_modules` is absent. The deterministic tier refuses that fallback so it cannot make an accidental package-network call. Install dependencies deliberately before running the rail.

Failures from required service commands are red and named by dependency. The Claude and contained Codex smokes are red if their required CLI/auth/containment path is missing or unavailable. A failed notes HTTP bind is marked `UNVERIFIED` only when the selftest fails at listener startup and an independent loopback bind is also denied by the sandbox; any host-capable route or assertion failure remains red. GUI/AppKit environment-denial messages are likewise reported as `UNVERIFIED`, never silently called green. The conductor/final host must clear unverified gates.

An abstaining service gate is never a PASS. A `normal` gate that cannot run because its apparatus or a precondition is missing exits 0 with a `[skip] ... SKIPPED: <reason>` line (gates print the shared `[precondition-missing]` marker). verify.sh reports it as `[verify][service][SKIP] <label>: <reason>`, counts it, and the tier and full summaries say how many gates were skipped rather than passed. A `required` gate that abstains is red. After the services tier, a meta-gate fails any service gate whose log shows both a PASS line and `[precondition-missing]`. The classifier lives in `scripts/service-gate-classify.sh` and has its own deterministic selftest.

The Codex service gate invokes the shipped `CodexProviderSmoke` helper with
`--all-shipped-pairs`. It derives the exact distinct pair inventory from canonical source defaults,
uses fixed synthetic prompt/input/output bytes, runs pairs sequentially through the shipping containment
runner, and never reads user settings or content. The installed-bundle deployment gate reruns the same
command against the installed helper and runner.

### The live Codex store is opt-in

The Codex all-shipped-pair verifier and the live catalog handshake (`--codex-catalog-live`) run the
production boundary. Pointed at a HOME, that boundary snapshots the installed Codex CLI into
`~/Library/Application Support/ViddyDictate/codex-executables/`, installs a runner snapshot into
`codex-runners/`, rewrites the compatibility receipt in `codex-home/`, and prunes `codex-executables/`
to the current snapshot plus one previous. verify.sh therefore never runs them against the real HOME
unless asked:

- Default (`VD_ALLOW_LIVE_CODEX_STORE` unset, or any value other than `1`): both gates run with
  `HOME` and `CFFIXED_USER_HOME` set to the rail's scratch home. Resolution, the bundle snapshot,
  `codesign --verify --strict`, the quarantine inside the containment runner, and the receipt are all
  exercised for real, and any refusal on that path is red. The scratch home is not logged in, so the
  smoke (run with `--abstain-if-not-logged-in`, as a `normal` gate) and the catalog gate each abstain
  with `[precondition-missing]` and are reported as SKIP, never PASS. The authenticated model calls,
  the staged-image pair, and the catalog handshake are not exercised. The scratch copy (about 230 MB
  for the real CLI) is deleted with the scratch root when the rail exits.
- `VD_ALLOW_LIVE_CODEX_STORE=1 ./scripts/verify.sh services` (or `full`): the two gates run against
  the real HOME and its logged-in dedicated Codex home, exactly as before, and the smoke is `required`
  again. verify.sh prints a `[verify][service][LIVE-CODEX-STORE]` line saying it will modify and prune
  the live Codex store before the services tier and again before the Codex gates.

The device-auth gate is unaffected: it runs the CLI in place with its own throwaway Codex home. Any
other value of the variable is ignored, and verify.sh says so.

The first launch of a build that can snapshot the bundle CLI does the same to an existing install, once:
it installs the bundle snapshot (about 230 MB) and prunes the old flat snapshots down to one. On the
maintainer's Mac that deletes 11 of 12 flat snapshots, about 2.5 GB. This is the retention design, and
the count is `CodexSnapshotRetention.retainedSnapshotCount`; whether a release may do it without asking
the user is pending ruling (a).

The rail intentionally excludes:

- `--mic-capture-test` and `--recorder-test`: real microphone capture.
- `--emit-theme-css`: internal build step already exercised by `build.sh`.

## Local model apps gates (Ollama, first-run window, Feature Tour)

The tier table above predates these gates and does not list them; they run in the tiers named
here. Each deterministic gate and the GUI gate carries built-in negative controls: deliberately
broken variants (mutants) of the code under test, run inside the gate, each of which the gate must
catch or it fails. The two services gates use a real Ollama and have no mutants; they abstain with a
`[skip] ... SKIPPED: <reason> [precondition-missing]` line when Ollama, or the model they need, is
absent, which verify.sh counts as SKIP, never PASS, and never unload a model they did not load.
`--ollama-live`'s two load/unload abstains (every usable model already resident; the target does not
fit the budget) are partial: its catalog checks ran and print PASS, so that line has no marker and is
still counted as SKIP.

| Flag | Tier | What it asserts | Negative controls (each must be caught) |
| --- | --- | --- | --- |
| `--ollama-catalog-selftest` | deterministic | `/api/tags`, `/api/show`, and `/api/ps` parse; vision, tools, and thinking come from capabilities only; cloud and embedding-only models stay out of the Local list; the KV-cache upper bound | A name-based vision detector; a parser that keeps cloud rows |
| `--ollama-transport-selftest` | deterministic | OpenAI-shaped requests become native `/api/chat` bodies (`keep_alive` is the configured window, `num_ctx`, `think` only for a thinking model, bare base64 images) and replies come back in the shape the existing clients parse | A translator that forwards the body unchanged; `keep_alive` hard-coded to 600; tool arguments left as an object |
| `--local-backend-codec-selftest` | deterministic | A 1.1.0 `models-power.json` round-trips byte-identical with no `localBackend` key; an Ollama pin survives; an unknown app decodes to LM Studio without losing the bundle; the same model id in two apps is two identities | `nil` written as `null`; a strict decoder; identity by model id alone |
| `--ollama-backend-selftest` | deterministic | The Ollama backend over a scripted server: server probe, catalog and `/api/show` cache, load with `keep_alive` and `num_ctx`, no reload of a model already resident with enough context, unload as `keep_alive: 0`, native chat bodies, error mapping, `OLLAMA_HOST` parsing, requests to a loopback `OLLAMA_HOST` and none to another machine | A load that always sends `/api/generate`; chat over `/v1`; no `/api/show` cache |
| `--search-retrieval-local-only-selftest` | deterministic | Web-search retrieval hands the local app a local model that fits, even after a global switch to Claude or Codex | The pre-fix accessor; an accessor that ignores the route; a Local-only filter that falls back to the configured search model |
| `--local-backend-routing-selftest` | deterministic | Routes resolve by app and model; the same id in both apps runs on the pinned app; fallback crosses to the other app, naming both, and never to Claude or Codex; an LM-Studio-only Mac resolves as 1.1.0 did | Resolution by id alone; no cross-app step; crossing to Claude when both apps are down |
| `--staff-pick-follows-app-selftest` | deterministic | An untouched Local route runs the effective Preferred local app's staff pick (on an Ollama-only Mac, email `gemma4:e4b`, cleanup and retrieval `qwen3-coder:30b`) and moves when the Preferred app changes, with nothing written; a customized route keeps its app and model; "Set every route to its staff pick" leaves routes following the app; an LM-Studio-only Mac resolves as 1.1.0 did and its `models-power.json` is byte-identical after load and save; an untouched route that must cross apps lands on the other app's staff pick, a customized one on the largest fit; an `OLLAMA_HOST` on another machine leaves Ollama unavailable with its reason and receives no request (chat, load, pull and start included), while `localhost` is accepted | No follow (email takes the largest fitting model); customized routes following too; a backend that accepts a non-loopback `OLLAMA_HOST`; opening the store writing the app into untouched routes; an untouched route crossing apps to the largest fit instead of the other app's staff pick |
| `--local-presence-selftest` | deterministic | One merged Local presence from both apps; Ollama alone is available; a pinned Ollama.app is opened once by path; a command-line Ollama is never started; the Preferred local app rule | Presence that reads LM Studio only; a starter that opens a command-line install; a preference that ignores what is installed |
| `--local-picker-merge-selftest` | deterministic | Route pickers: one app is byte-identical to the pre-Ollama picker; two apps are grouped and labelled; selection by app and model; an LM Studio pick writes no `localBackend` key | Selection by id alone; always naming the app; writing `localBackend` for LM Studio |
| `--ollama-installer-selftest` | deterministic | Every redirect hop is checked against the allowlist before it is requested; disk-image type and length; bundle id, `codesign`, and Team ID; no overwrite; the approval wait; pull progress never goes backward | An allowlist that checks only the first host; no Team ID check; progress that reports raw bytes and goes backward |
| `--installer-local-steps-selftest` | deterministic | Local install plans; LM Studio's CLI is ready before its first model row; the app choice lists LM Studio first; the point-of-use offer's model follows the app: the Ollama choice queues Ollama then the feature's Ollama staff pick (email `gemma4:e4b`, cleanup and prompt prep `qwen3-coder:30b`), an Ollama-only Mac is offered that pull alone with no LM Studio row, an LM-Studio-only Mac's offer matches 29e3f47's literals, and a 16 GB Mac is never offered `qwen3-coder:30b` | A plan with no CLI-ready step; Ollama listed first, or as LM Studio's equal; an Ollama choice that queues no model; an Ollama-only Mac offered LM Studio; an Ollama pull with no fit check |
| `--local-apps-setup-selftest` | deterministic | The Setup tab's Local model apps rows: states, buttons, no Start or Open for a command-line Ollama, the Ollama install warning, LM Studio recommended only when neither app is installed, the Preferred choices | Start on a command-line Ollama; Ollama listed first; Ollama recommended; an app-neutral headline on an LM-Studio-only Mac |
| `--first-run-setup-selftest` | deterministic | The first-run window's LM Studio / Ollama / Skip choice, Ollama's rows and queue, Skip, the memory-fit check on Ollama rows, and the launch rule (fresh install shows the window; a working earlier install does not) | Ollama listed first; Ollama recommended; a launch rule that shows the window to upgraders; a rule that is always true; a fit check keyed on LM Studio's model id |
| `--staff-picks-copy-selftest` | deterministic | The exact Staff pick strings, none of the retired ratified wording on screen, and ratification provenance still stored | A badge that still says UNRATIFIED; a prompt label that still says Tested default |
| `--local-capacity-backends-selftest` | deterministic | The Ollama estimate is tags size plus KV times 1.15; eviction never touches a model ViddyDictate did not load, in either app; recency by ViddyDictate's own stamps; a larger resident context is reused; LM-Studio-only decisions are unchanged | An estimate sized from `/api/ps`; eviction keyed by id alone; a policy that reloads a larger resident context |
| `--resident-fit-selftest` | deterministic | Route resolution does not charge an already-resident local model twice: with the cleanup model (17.2 GB) and the email model (6.9 GB) resident and wired at 3.4 + 17.2 + 6.9 GB against a 33.87 GB budget, cleanup and retrieval stay pinned on the first and email and synthesis on the second; the same models not resident still step down; residency is per app; when nothing installed fits, the reason says it does not fit the memory budget, and an empty catalog keeps "local pin has no installed model"; the resident read is reused only while fresh (on the never-waiting main thread, a last known answer up to 300 s old while wired memory has not moved), never blocks the main thread, and a slow or failed read is the empty set; after a scripted `ModelManager` loads both models, a main-thread resolution with no live read keeps all four routes pinned (`RecentLocalLoads`), a use restarts a model's idle window, an unused model's ends, and ViddyDictate's own unload and Unload all end it at once; web search's retrieval-then-synthesis sequence resolves the same pinned models on a second question; a stale record is refused by `ModelManager` past the budget and dropped | The 1.1.0 double-counting fit (no resident set); a backend-blind resident set; the live read alone, `ModelManager`'s record not consulted (ffa0a3c); a record that never expires |
| `--ollama-client-wiring-selftest` | deterministic | Each surface's real client sends `/api/chat` with that surface's `num_ctx`, `think`, and `keep_alive` on an Ollama route, and LM Studio's unchanged request on an LM Studio route; a warm vision helper is not unloaded | Clients that ignore the resolved app; retrieval at 8,192 tokens; cleanup with `think` on; a vision pass that always unloads |
| `--feature-tour-selftest` | deterministic | Every built-in hotkey is taught by some page; chords come from the live hotkey map; a fresh install sees the tour once and an upgrade never automatically; the menu item exists; no retired wording | A page list missing a command; a renderer that always draws the latch key as Space; a page that types a chord; a first-show rule that owes every install the tour |
| `--feature-tour-render` | gui | Every page renders from stubbed facts under both the light and the dark system appearance (`-light`/`-dark` PNGs plus the stable dark name), and the two renders are the same pixels; the page paints its own opaque phosphor panel, so every capture is opaque; no clipped or truncated text, the footer below the content, one height that fits without scrolling, live rows on pages 2 and 8, and the practice states on page 3; no empty title, body line or button title; every label is 4.5:1 by colour resolution (each text colour and every fill behind it, resolved under the drawing appearance); the title is 4.5:1 by colours and by pixels; every enabled button title is 4.5:1 against its own cell in the pixels; all 14 page dots are counted in the pixels at 3:1, the current one distinct | An empty page must fail the ink check; a white title on a white page must fail the title check by colours and by pixels; a page drawn on nothing (the S7 failure) must fail the title, button, dot and opacity checks; a one-dot strip must fail the dot check |
| `--feature-tour-onscreen-proof <dir> [seconds]` | gui (opt-in, not run by `verify.sh`) | The real tour window, in the test app with stubbed facts, steps through all 14 pages; each page prints its window number for an outside `screencapture -o -l <n>` and is held for the given seconds (default 1); an in-process `CGWindowListCreateImage` capture is attempted and reported | None: it is a photography aid, and exits non-zero only if a page never reached the screen |
| `--capture-exclusion-probe <dir> --real-hud --deck off\|on` | gui (opt-in, not run by `verify.sh`) | Over a full-screen yellow backdrop, the real HUD box, info pill and mode badge are captured by `screencapture -x` with the hide switch off, then on with no re-show and the Deck pinned; only the main display is captured and only each overlay's rectangle is kept in `<dir>`, named by Deck setting; the full image lives in a per-capture `viddydictate-capture-probe-*` directory in the temporary directory, removed at once (a killed run can leave it: delete by hand) | Exits non-zero unless every overlay shows with the switch off and, with it on, matches the backdrop (Deck off) or still shows (Deck on); an off-screen, moved or replaced overlay, an unapplied Deck result, a capture over its time limit or refused, or a crop that cannot be written is void |
| `--ollama-live` | services | A real Ollama: a clean catalog; a model loaded with a 20-second window shows the right expiry in `/api/ps`, unloads, and leaves every model it did not load resident | None; abstains when Ollama is absent, stopped, or has no usable model |
| `--ollama-transforms-live` | services | One real cleanup and one real email on `gemma4:e4b` with a 20-second window, with no reasoning text in the output, then the model leaves `/api/ps` on its own | None; abstains when Ollama or `gemma4:e4b` is absent, the model is already resident, or the memory guard refuses the load |

### Feature Tour pages — MAC-PENDING

On macOS, render and step through all 14 tour pages. Check the Screenshot tray page copy and its
Appearance settings link, and confirm the Stickies page retention and markdown text is readable and
fits without clipping.

### Recent clipboard — MAC-PENDING

On macOS, open the Recent clipboard pop-up and confirm capture exclusion, placement beside the pointer,
Esc dismissal, click-outside dismissal (including another ViddyDictate window), and that picking a row
restores that item's clipboard contents and closes the pop-up. Check both empty states: “Nothing copied
yet.” and “No items that can be copied again.”

| Slice 1 repair check | State | Required Mac evidence |
| --- | --- | --- |
| Header, Close, and newest-first rows | MAC-PENDING | Open with 1, 2, and 5 entries; newest is at top, all rows lie below header, Close remains clickable. |
| Failed clipboard write and retry | MAC-PENDING | Force a write failure; one readable error line sits below all previews, above History; every row remains usable and a successful retry closes. |
| Eviction while open | MAC-PENDING | Open picker, copy until a displayed history entry is evicted, then pick it; retained displayed snapshot restores, or a write failure leaves the error line visible. |
| Snapshot release on dismissal | MAC-PENDING | Dismiss picker, clear History, and verify the picker no longer retains displayed entry payloads; reopen shows current History. |
| Every outside mouse button | MAC-PENDING | Left, right, and middle clicks outside dismiss through local (another ViddyDictate window) and global (another app) monitors; repeat open/dismiss to check cleanup. |
| Held picker key and existing repeats | MAC-PENDING | Hold wakeup+C through repeat: opens once; release C and press again: closes once. Repeat with a rebound picker key. Level up, Recent dictations, and custom chords still dispatch every repeat as in base. |
| Unbound tour and ownership | MAC-PENDING | With Input Monitoring denied and a visible custom C mode (including blank prompt), open tour first: plain unbound text, no key animation. |
| Restore and wakeup conflicts | MAC-PENDING | Undo/wakeup on C survives Restore All; restoring Undo cannot take a rebound clipboard Z, keeps both bindings visible, and reports that Z is already used by Recent clipboard; wakeup C rejects Shift+C in either assignment direction. |
| Mac self-test target | MAC-PENDING | Build both targets, including all five repaired SelfTest files; parsing on Linux does not establish AppKit type checking. |

### Screenshot tray (slice 2) — MAC-PENDING

On macOS, enable the screenshot tray in Appearance and verify the screenshot-folder permission/status,
arrival stability and ImageIO filtering, latest-wins behavior, display/corner placement, no-focus behavior,
CaptureExclusion behavior, hover enlargement and timer pause/resume, single/double/right-click gestures,
marked clipboard writes, and drag-copy delivery. Confirm the staged copy remains available for 24 hours,
its sidecar deadline controls launch cleanup, failed staging never starts a drag, moving an item to Trash
retires Show latest screenshot, folder changes retire the old item/watch, and Open screenshots folder
follows the active capture folder.

| Slice 2 check | State | Required Mac evidence |
| --- | --- | --- |
| Folder permission, baseline, and recovery | MAC-PENDING | Denied/unavailable folder stays idle; first successful listing is only a baseline; a later arrival appears once. |
| File acceptance and stability | MAC-PENDING | Accepted PNG/JPEG/HEIC/TIFF names show only after stable nonzero bytes and ImageIO decode; rejected names, symlinks, directories, and undecodable data stay untouched. |
| Latest wins and timer tokens | MAC-PENDING | Newest birth date then name wins; replacement resets duration; old timer cannot hide replacement; duration changes apply live. |
| Placement, hover, and capture exclusion | MAC-PENDING | All four corners remain inside visibleFrame; correct display follows pointer; hover enlargement caps and animates, pauses expiry, and registers with CaptureExclusion including Deck exception. |
| Gestures and clipboard markers | MAC-PENDING | Single/double click do not both fire; context actions work; image/path writes use SyntheticPasteboard and do not enter History. |
| Drag-copy staging and deadline | MAC-PENDING | Receiver gets staged copy; failed/partial staging starts no drag; sidecar expiry is honored at 24 hours and by launch sweep. |
| Folder change and menu availability | MAC-PENDING | New folder takes fresh baseline and retires old item; Show latest visibility follows eligible item; Open folder follows active folder. |
| Small floating panel and Close | MAC-PENDING | Tray is borderless, floating, non-activating and capture-excluded; thumbnail longest side is 72 pt, Close appears on hover and dismisses only the captured item id. |
| Hover enlargement | MAC-PENDING | Pointer rest of 0.15 s enlarges in place, anchored to selected corner; dimensions stay within 480 pt and 40% of visibleFrame; leaving shrinks after 0.2 s. |
| Enlargement motion and expiry pause | MAC-PENDING | Growth is 0.12 s unless Reduce Motion is enabled; expiry pauses while enlarged and restarts for the full configured duration after shrink. |
| Tracking and fixed Escape | MAC-PENDING | Hover tracking uses activeAlways while another app is frontmost; tray never takes focus; Esc dismisses the enlarged tray. |
| Single and double click | MAC-PENDING | Single click opens after the system double-click interval; double click reveals in Finder without also opening the file. Replacement during the delay does not redirect the action. |
| Right-click actions | MAC-PENDING | Copy image PNG, Copy file path, Show in Finder, Move to Trash and Dismiss act on the item id captured when the menu opened. |
| Drag staging metadata | MAC-PENDING | Drag uses a staged same-name copy beneath the bundle cache directory; staged byte size and modification time match the source and deadline sidecar is 24 hours from drag. |
| Mac self-test target | MAC-PENDING | Build both targets and run panel, watcher, capture exclusion, gesture, drag, and Trash checks; Linux parsing does not establish AppKit type checking. |
| Disable/folder switch with queued callbacks | MAC-PENDING | Rapidly toggle and switch folders during candidate decoding; old watcher generations cannot restore a panel or menu target. |
| Hover reentry and display binding | MAC-PENDING | Leave/reenter within 0.2 s; old shrink does not run. Move pointer to display B during shrink or change corner; item remains on arrival display A. |
| Close/Escape and replacement | MAC-PENDING | Hold Close on A while B arrives, release; B remains. Esc acts synchronously on the enlarged item's captured id/token; disable invalidates all panel gestures. |
| Held second click | MAC-PENDING | Hold the second mouse-down beyond the first click deadline; no Open occurs, release reveals only once. |
| File replacement during actions | MAC-PENDING | Open A's menu, replace its path with B (also test inode reuse with changed birth date); Open, Reveal, copy, staging and Trash refuse B. |
| Folder vnode recovery and content polling | MAC-PENDING | Enable with folder missing, then create it; baseline only, later arrivals work. Rename/recreate at same path; vnode reattaches, fresh baseline. Finish a pending write with no directory changes; 0.5 s checks decode it. |
| Default macOS screenshot name (slice 9) | MAC-PENDING | Take a real screenshot with macOS default naming (U+202F before AM/PM) into the watched folder; the tray shows it. |
| Small image and wide image scaling | MAC-PENDING | 32 pt image rests at 72 pt and enlarges to display cap; 1000×500 on 1200×800 reaches 480×240. |
| Restart drag cleanup | MAC-PENDING | Relaunch one hour after staging; remaining 23-hour cleanup runs without another restart. |
| Duration and observer ownership | MAC-PENDING | Type 0 with no selected preset: Until I dismiss it is selected. Repeatedly create/release Appearance views; released status labels receive no notifications. |
| Round 2 descriptor-bound image/staging | MAC-PENDING | Replace A with same-name B during candidate inspection, panel display, Copy image and staging. A's inode/birth/size/decoded bytes stay together; B waits for its own two size observations. Staging either uses A's opened fd or refuses with one log line. |
| Round 2 Trash final identity check | MAC-PENDING | Replace A before the final Trash check: B is refused. Instrument the final check/call boundary. macOS trashItem is path-based: replacement inside the single API call remains an unclosable residual window. |
| Round 2 last deadline inspection | MAC-PENDING | Finish same-size image metadata just before 30 s without a directory event. The next 0.5 s tick attempts decode before expiry and delivers if size is stable. Growth at deadline gets a final decode attempt but cannot bypass stability. |
| Round 2 folder watermark reset | MAC-PENDING | Rename/recreate the watched directory at the same path; baseline only. Move in a matching image older than the previous folder's watermark: it appears. Old targets and gestures are retired. |
| Round 2 symlink retarget | MAC-PENDING | Watch a symlink to A, retarget it to populated B while A survives. On the next tick B becomes a fresh baseline, Open folder targets B, existing B images are not announced; later arrivals work. |
| Round 2 worker responsiveness and cancellation | MAC-PENDING | Slow folder enumeration and decoding while using mouse/dictation UI. Work runs on the serial worker; disable/change folder during queued work and confirm generation checks discard old results. |
| Round 2 refused drag logging | MAC-PENDING | Delete/replace A before drag, between controller validation and fd open, and after staging before session start; also force copy/sidecar failure. Each refused/failed drag logs exactly one line and starts no session. |
| Round 2 same-item double click | MAC-PENDING | Click A, let B arrive, click B within the interval: each follows its own delayed Open. Two clicks classified by AppKit as a double click on B reveal once with no Open, including holding the second mouse-down past the original deadline (round 3 preserves separate AppKit single clicks). Dragging, Close, right click and folder changes reset click recognition. |

| Slice 2 round 3 check | State | Required Mac evidence |
| --- | --- | --- |
| Pending file vnode events and cancellation | MAC-PENDING | While a candidate is undecodable, finish metadata with a same-size child write and no directory change. Its own write/extend/attrib vnode source triggers inspection before the next timer tick. Check unreadable candidates use O_EVTONLY; delivering, expiring, removing, disabling, losing listing access and changing folders cancel each source and close its duplicated fd. |
| Unreadable baseline file | MAC-PENDING | Enable with a validly named, valid PNG denied read access in a listable/searchable directory. Grant read without moving or rewriting: no arrival. Create a new inode with the same name: one arrival after stable decode. |
| AppKit separate singles versus double | MAC-PENDING | On an enlarged image click the far left and far right within the system interval, with AppKit clickCount=1 for each: two independent delayed Opens and no Reveal. A same-item clickCount>=2 cancels only its preceding Open on mouse-down and reveals on mouse-up, including a held second click. A replacement id never reveals from the old sequence. |
| Sleep and pending deadline | MAC-PENDING | Suspend with an undecodable candidate, complete it without size change at 45 s, resume at 60 s: expire and never deliver or restart it. Complete at 29 s and resume at 60 s: stable successful decode may deliver. Undecodable, unstable, missing-mtime or pre-window-mtime candidates expire at/after the deadline. |
| Gesture targets and image memory | MAC-PENDING | Feed at least 65 distinct 3840x2160 arrivals: retain one displayed decoded image, no old-image history. Pending Open and open context menu on A still act on A after more than 65 replacements; completion/cancellation clears their metadata target. Timeout/dismissal releases the panel image; timed-out latest holds metadata only. |
| Show latest reload and invalidation | MAC-PENDING | After timeout use Show latest: descriptor-bound read and ImageIO decode run off main and restore the same id with a fresh expiry. Replace the source, deliver a newer item, dismiss, disable or change folder during reload: stale result never restores a retired item. |

### Screenshot tray cleanup (slice 3) — MAC-PENDING

| Slice 3 check | State | Required Mac evidence |
| --- | --- | --- |
| Cleanup preference and live cancellation | MAC-PENDING | Verify "Clean up screenshots I use" defaults off, persists, applies live, and turning it off or disabling the tray during the two-second wait leaves the original in place; quit during the wait also leaves it in place. |
| Drag completion destination and operation | MAC-PENDING | Accepted copy outside all ViddyDictate windows arms cleanup; drops in any visible ViddyDictate window, over an overlapping external window, on the tray, and canceled/rejected/non-copy operations preserve the source. |
| Age, identity, size and modification time | MAC-PENDING | At drag completion require source identity (inode and birth date), size, and mtime to match the displayed item and both staging observations; test replacement, inode reuse with changed birth date, size change, mtime change, and a source modified less than 30 seconds before drag. Every difference preserves it. |
| Delayed Trash request and one-shot behavior | MAC-PENDING | After an eligible accepted copy, source remains for two seconds then moves through FileManager.trashItem; duplicate completion cannot issue another request. Force trashItem failure: source remains and exactly one log line is written. |
| Non-use actions | MAC-PENDING | Show, timeout, dismiss, replacement, single/double click, Show in Finder, Copy image, and Copy file path never arm cleanup. |
| Mac self-test target | MAC-PENDING | Build both app and self-test targets; Linux Foundation runner and parse checks do not establish AppKit protocol/type correctness. |

### Screen recordings (slice 4) — MAC-PENDING

On macOS, verify matching `.mov` and `.mp4` recordings remain pending until nonzero size is unchanged
for 1.5 monotonic seconds, AVAsset is readable with positive duration, and a first frame is available.
Check the play badge and all recording menu actions, including that Copy file publishes the original
file URL through the marked pasteboard writer and does not arm cleanup. Confirm click, reveal, staged
drag, hover enlargement, and cleanup retain slice 2 and 3 item-id/token behavior.

| Slice 4 check | State | Required Mac evidence |
| --- | --- | --- |
| Recording candidate validation | MAC-PENDING | `.mov` and `.mp4` wait for 1.5 seconds of unchanged nonzero size, a readable positive-duration AVAsset, and an obtainable first frame; failed frames retry for at most 30 seconds, then drop untouched. |
| Recording presentation and actions | MAC-PENDING | First frame has a play badge; click opens, double click reveals, hover enlarges, and the recording menu offers Copy file, Copy file path, Show in Finder, Move to Trash, and Dismiss. |
| Original URL, drag, and cleanup | MAC-PENDING | Copy file carries the original URL and is SyntheticPasteboard-marked; drag carries the staged copy; either copy menu item never arms cleanup; accepted external drag follows slice 3 cleanup checks. |
| Replacement and delayed jobs | MAC-PENDING | Replace recording A with B during candidate decode, delayed click, reload, context menu, drag, or cleanup wait; no operation is redirected to B and stale jobs cannot hide or trash it. |
| Mac self-test target | MAC-PENDING | Build both app and self-test targets; Linux Foundation tests and parse checks do not establish AVFoundation/AppKit runtime behavior. |

### Mac repair round 2 — vdmacfix-r3 (2026-12-16)

Repair against checkout `9e62bc6`, using the supplied mac2 worker-result.txt,
full-tray-models.txt and full-render.txt. No app launched, Mac contacted, or commit made.

| Finding | Classification and cause | Repair and evidence |
| --- | --- | --- |
| G1, R3 M2 unreadable baseline | Stale URL comparison (Mac confirmation pending). Enumeration can spell the temporary parent `/private/var/...` while the fixture spells `/var/...`; URL equality is not filesystem identity. | Canonicalize both listing and fixture URLs, as the adjacent two folder-symlink assertions already do. Split listing membership and read-descriptor refusal into independent assertions; the read denial requirement is unchanged. `OpenFile` uses `open(O_RDONLY | O_NOFOLLOW | O_NONBLOCK)` and checks the descriptor with `fstat`; it does not use `O_EVTONLY` unless explicitly requested. Mode 0 denies an ordinary owner's read; root can bypass it. No evidence here establishes the Mac runner's uid or the failing half of the old compound assertion. |
| G2, dark Back glow negative control | Stale pixel probe: a page dot is sampled as glow. Since `1bf9e07`, the tour grew from 13 to 14 pages. The Dictation-only 32 pt tightening changes uniform page height, but not footer-relative horizontal geometry. | At width 620, margin 24 and button widths 90, Next starts at x=506, Back at x=406, and the old probe is x=403 at button y+14. Thirteen dots span x=223…398; fourteen span x=216…405, with the last dot at x=398…405 and y+10.5…17.5. Thus the probe now hits that dot. Sample at button quarter height (y+7), above the dots and still 3 pt left of the button. Both positive and negative controls use this probe; the threshold and requirement for BOTH layer and pixel failures are unchanged. Product styling remains unchanged: Back has shadow opacity 0 and masks enabled; Next has radius 10 and opacity 0.55. |

Validation on Linux:

- `/home/viddyslap/.local/swift-6.4.2/usr/bin/swiftc -parse scripts/linux-check-tray-main.swift`: rc=0.
- `/home/viddyslap/.local/swift-6.4.2/usr/bin/swiftc -parse Sources/SelfTest/FeatureTourRender.swift`: rc=0.
- `mkdir -p /tmp/vdtl; HOME=/tmp/vdtl TMPDIR=/tmp/vdtl bash scripts/linux-check-tray.sh`: rc=0.
- `bash scripts/linux-check-clippop.sh`: rc=0 (25 checks).

Mac rerun remains required; Linux parsing does not establish AppKit runtime behavior.
For G1, run tray-models as the ordinary user: both the canonical membership and
mode-0 read-descriptor refusal assertions must pass independently. If refusal fails,
record effective uid, file mode/owner and the ordinary read-open result/errno before
changing product code; quarantine does not explain two URL spellings.
For G2, capture the hosted page-2 footer and compare RGB at (403, buttonY+14)
and (403, buttonY+7) with the margin at x=12 at each height. The first coordinate
should hit the last dot; the second must have distance below 0.05 from the panel,
while Next's quarter-height sample must retain distance at least 0.05. Rerun the
positive glow rows and the negative control. The supplied Mac run's two known
`practice box ALIVE` (VDTOUR LEAK1) failures remain outside this repair.

### Screenshot tray custom folder (slice 8)

| Check | State |
|---|---|
| Choose… opens a directories-only panel at the current folder; creating and selecting a directory saves it. Cancel leaves the setting unchanged. | MAC-PENDING |
| Appearance > Screenshot tray shows Folder: with the home abbreviated to ~ and Automatic: follows macOS or Custom; controls follow tray enabled state and fit inside the card. | MAC-PENDING |
| Change folders with an item visible and a pending drag/cleanup: old item retires, old jobs cannot act on the new folder, existing contents form a fresh baseline; a new screenshot saved there shows the tray. Open screenshots folder and Show latest use the new folder. | MAC-PENDING |
| Use automatic clears the override and restores the macOS capture location (Desktop if unset). | MAC-PENDING |
| Round 3 M1: In Automatic mode, watch A with a latest item, change the macOS capture location to B, and open Appearance before the next watcher tick: Folder row, Choose panel starting directory, and Open screenshots folder all use A; Show latest still targets A. Leave Appearance open through adoption: the existing status notification refreshes the row to B, Choose and Open use B, A's latest retires, and B gets a fresh baseline. Repeat with a symlink retarget. Disabled tray shows the configured destination; invalid custom path shows the configured value and invalid status, and Open does nothing. AppKit controller/watcher timing requires a Mac. | MAC-PENDING |
| Round 3 S1: Replace the watched directory with a regular file, then invoke Open screenshots folder both before and after the next watcher tick. No file opens. The unreadable status appears and the tray stays idle. NSWorkspace action requires a Mac. | MAC-PENDING |
| Remove the selected directory or replace it with a file: Can't read the screenshots folder appears and the tray stays idle without watching Desktop. | MAC-PENDING |

### Slice 10 Move/Custom foundation (partial implementation)

Hover enlargement now defaults **off** for every untouched preference; saved true/false values
survive registration, Reset audio defaults, and Reset position. Enable hover explicitly before
running existing enlargement timing cases. Custom storage uses version 1 UUID-keyed normalized
records and last-display identity. Audio reset retains these keys; position reset alone clears
them and selects Lower right. The controller and Settings card do not yet expose Custom or Move.
The following rows describe required acceptance work, not implemented behavior claims.

| Move/Custom acceptance case | State | Required observation on macOS 26 and 27 |
|---|---|---|
| Context menu and Settings navigation | MAC-PENDING | Existing file action order; Move tray, four corners plus Custom, Tray settings, Dismiss; active file drag prevents move entry. No Dock option. |
| Move presentation | MAC-PENDING | Rest-size outline, neutral tile without file actions, separate non-hit label; three 180 ms wiggles ±1.5°/2 pt returning to zero; Reduce Motion steady; stop on press/exit. |
| One-shot movement | MAC-PENDING | 4 pt threshold; pointer delta moves window; click stays armed; one validated drop selects Custom once; no file staging, clipboard or cleanup. |
| Cancellation and monitors | MAC-PENDING | Esc priority, outside click delivered normally including app windows, Cancel move menu, 15 s idle reset on activity, no timeout while held; disable/quit/folder retirement/topology cancels and removes monitors/animations. |
| Drop failure | MAC-PENDING | Unresolvable UUID restores selection/map and reports “Couldn't remember that spot”; no guessed identity. |
| Entry display | MAC-PENDING | First thumbnail entry starts at its current rest frame/display; empty Custom from card starts on Settings display; saved Custom uses saved or main/first fallback. |
| Lifetime and concurrency | MAC-PENDING | Hover/click/dismiss/cleanup suppressed in move; latest pending admitted arrival only; invalid pending resumes valid current with original deadline; expired current expires; neither valid retires tile. Invalidated reload cannot replace preview; Show latest defers and revalidates. |
| Display recovery | MAC-PENDING | Live Custom falls back to CG main then first and returns on reconnect without saving fallback; corners retain temporary display through Show latest; no screens hides; mirrored areas deduplicated. |
| Relayout expiry and hover | MAC-PENDING | Running deadline unchanged; enlarged forced shrink outside Move starts one duration only; Custom hover centers/clamps and returns exactly to rest; Move entry force-shrinks immediately without starting expiry; exit restarts a paused lifetime once using the item's carried duration, never at deferred button release; hover entry is ignored throughout Move and requires leave/reenter after every exit, including deferred press release. |
| Settings card | MAC-PENDING | Position includes Custom; Place and Reset; reset disabled without records; visible hover toggle/hint and failure status; measured card does not overlap later controls and page fits 760 pt. Placement while disabled does not start watcher or request folder access. |
| Normal gestures and permissions | MAC-PENDING | Image/recording drags and cleanup unchanged after exit; capture exclusion retained; no focus theft or new permissions; outside click/timeout remains usable without global Esc permissions. |

| Slice 10C Settings tray check | State | Required evidence |
|---|---|---|
| Custom Position popup | MAC-PENDING | Four readable corner labels plus Custom; empty Custom enters placement and retains prior selection on cancel; saved Custom restores saved spot; corner changes retain custom records. |
| Place and Reset buttons | MAC-PENDING | Place forwards to startTrayMove; both follow tray enabled state per slice 10C checklist; Reset additionally disabled without saved records and alone clears locations/selects Lower right. |
| Hover and move status | MAC-PENDING | Hover reflects stored choice/default off; hint visible; VDScreenshotTrayMoveStatus message appears on one line, including failure text, without retaining a destroyed card observer. |
| Settings tray layout | MAC-PENDING | Card 260 → 360 pt; lower folder controls shifted +100 pt (270/292/330), final status bottom 346 inside 360; Appearance scroll document follows card maxY +16. Existing 700×680 Settings window stays below 760 pt; scroll through all controls with no overlap. No dependent Settings height constants found in Sources/SelfTest; FeatureTourRender 760 pt page caps are unrelated and unchanged. |
| Slice 10C Linux verification (2026-12-17) | PASS | swiftc -parse Sources/App/SettingsWindow.swift rc=0; swiftc -parse -D SELFTEST Sources/App/SettingsWindow.swift rc=0 (Swift 6.4.2 path); bash scripts/linux-check-tray.sh rc=0; bash scripts/linux-check-clippop.sh rc=0 (25 checks); git diff --check rc=0. AppKit compilation and visual/interaction evidence remain MAC-PENDING. |

| Slice 10B panel/controller | State | Required Mac evidence (26 and 27) |
|---|---|---|
| Context menu | MAC-PENDING | File actions, separator, Move tray, checked Position submenu, Tray settings, Dismiss; moving offers Cancel move only. Beside Dock deferred. |
| One drop and cancellation | MAC-PENDING | 4 pt threshold, one validated Settings commit, failed UUID status, click stays armed, Esc/outside click/15 s idle, no timeout while held; all monitors removed on exit. |
| Move presentation | MAC-PENDING | Neutral tile and separate non-hit label; three 180 ms ±1.5 degree/2 pt cycles return to zero; stop on press; Reduce Motion steady outline. |
| Move isolation/lifetime | MAC-PENDING | No file gestures/cleanup/hover while armed; latest pending wins; invalid pending discarded; displayed item resumes existing deadline or expires; reload token invalidated; disabled tile removed on exit. |
| Live display recovery | MAC-PENDING | Custom fallback on CG main/first and return without writes; corners keep fallback through Show latest; running expiry retained and forced shrink starts duration once; ordinary press/staging/drag/menu defers relayout. |
| Settings entry and normal gestures | MAC-PENDING | startTrayMove forwards Settings display; placement while disabled does not enable watcher; thumbnail starts at rest; hover requires leave/reenter; capture exclusion, image/recording drag and cleanup regressions. |
| Slice 10B Linux verification (2026-12-17) | PASS | Swift 6.4.2 -parse of ScreenshotTrayPanel.swift, ScreenshotTrayController.swift and AppDelegate.swift, ordinary and -D SELFTEST: rc=0 each; bash scripts/linux-check-tray.sh rc=0; bash scripts/linux-check-clippop.sh rc=0 (25 checks); git diff --check rc=0. Parsing does not typecheck AppKit. Tray settings opens Appearance; automatic scrolling to tray card remains unimplemented. |

### Repair A — current Settings guide (2026-12-17, supersedes Slice 10 historical guidance above)

The head tree exposes Move tray and five Position choices: Lower right, Lower left,
Upper right, Upper left, and Custom. Beside Dock is deferred to the second design slice
and is not exposed in this tree. Settings > Appearance
has Place the tray now and Reset position. Position and Place remain available with Show new
screenshots off; Reset is disabled only when no custom display records exist. Placement does
not enable the watcher. Place passes the Settings window's screen to the shared move flow.
Custom identifies the saved display by its presentation name (UUID remains the identity).
The card reads retained controller placement status at construction and follows status,
settings, and screen changes, including failures that occurred before Settings opened.
Tray settings opens Appearance and scrolls the tray card into view. Earlier statements that
Custom/Move are unexposed, buttons follow enabled state, or
tray-card scrolling is unimplemented describe historical slices and do not describe this tree.

| Repair A acceptance | State | Required evidence on macOS 26 and 27 |
|---|---|---|
| M1 disabled watcher | MAC-PENDING | Turn watcher off; Position and Place work; empty Custom enters neutral placement; cancel/drop does not enable watcher or ask folder access. Reset works with records while off and is disabled without records. |
| M6 retained status and identity | MAC-PENDING | Fail a thumbnail drop before opening Settings: failure remains visible. Saved Custom identifies its display; unplug reports “Saved display unavailable; using saved position on Main display”; reconnect refreshes summary/status without writing fallback coordinates. Long text has full tooltip. |
| M7 menu navigation | MAC-PENDING | From closed Settings or another tab, and after scrolling Appearance elsewhere, Tray settings selects Appearance and brings the entire tray card into view. Place uses this window's screen when no saved location exists. |
| Repair A Linux checks | PASS | /home/viddyslap/.local/swift-6.4.2/usr/bin/swiftc -parse Sources/App/SettingsWindow.swift rc=0; same command with -D SELFTEST rc=0; bash scripts/linux-check-tray.sh rc=0; bash scripts/linux-check-clippop.sh rc=0 (25 checks); git diff --check rc=0. Parse does not typecheck AppKit or prove interaction behavior. |

## Repair B — 2026-12-17 (no commit, Linux)

Only controller/panel/AppDelegate/model and Linux tray cases changed by this repairer. Concurrent Settings repair is a separate lane. AppKit is parsed, not typechecked or executed on Linux.

| Finding | Cause | Fix file:line | Proof |
|---|---|---|---|
| M2 | Settings reused visible thumbnail placement priority | Sources/App/ScreenshotTrayController.swift:339 | Settings entry resolves saved Custom first, otherwise supplied Settings screen; thumbnail entry explicitly opts into current frame. MAC-PENDING: visible item B / saved A and no-saved Settings A. |
| M3 | Move cleared the image and recording badge unconditionally | Sources/App/ScreenshotTrayPanel.swift:68 | Preserves displayed content; neutral label only with no image. MAC-PENDING: screenshot and recording wiggle, neutral tile, Reduce Motion. |
| M4 | Ownership used safe visible rectangles | Sources/App/ScreenshotTrayModel.swift:282; Sources/App/ScreenshotTrayController.swift:338 | Full frame ownership separate from visibleFrame normalization. Linux cases pass for Dock-band center, cross-display center and pointer fallback. MAC-PENDING: actual multi-display release. |
| M5 | Hover size used arrival display limits | Sources/App/ScreenshotTrayController.swift:250 | Computes hover dimensions from resolved Custom display before centering/clamping. MAC-PENDING: large arrival / small pinned display. |
| M6 controller | Status was transient notification only | Sources/App/ScreenshotTrayController.swift:24; Sources/App/AppDelegate.swift:7 | Stored status, change notification, saved display name and unavailable-display message, retained failed-drop message. MAC-PENDING: open Settings after failure and unplug/reconnect. |
| M7 AppDelegate | Menu opened ordinary Appearance position | Sources/App/AppDelegate.swift:9 | Calls agreed showTraySettings method. MAC-PENDING: card visible on menu navigation. |
| M8 | Orphan test used arrival display | Sources/App/ScreenshotTrayController.swift:415 | Stores actual presentation display at show; interaction hold hides only if that display disappears. MAC-PENDING: pinned B with arrival A, remove each separately during menu/press. |
| M9 | Hidden retained items skipped display recovery | Sources/App/ScreenshotTrayController.swift:402 | Arrival fallback resolved before visibility guard and on frame resolution, including asynchronous Show latest completion. MAC-PENDING: expire on B, unplug/reconnect, Show latest stays on fallback. |
| M10 | Move entry started paused expiry prematurely | Sources/App/ScreenshotTrayController.swift:344; Sources/App/ScreenshotTrayController.swift:390 | Entry force-shrinks without starting paused expiry. MAC-PENDING: enlarged five-second item survives all six seconds in Move; cancel starts five seconds at exit. A running deadline remains unchanged and expires at exit if elapsed. See the Round 11 Move hover simplification row below. |
| M11 | Forced shrink only resized hidden panel | Sources/App/ScreenshotTrayController.swift:426 | Deferred relayout explicitly presents restored rest item then starts duration once. MAC-PENDING: enlarged menu hold, unplug, close menu; repeated topology events preserve deadline. |
| M12 | Outside monitors omitted middle/other buttons | Sources/App/ScreenshotTrayController.swift:355 | Both monitors include otherMouseDown; local monitor returns original event. MAC-PENDING: middle click in another app and ViddyDictate window. |
| M13 | Held-state changes did not invalidate cursor rects | Sources/App/ScreenshotTrayPanel.swift:144; Sources/App/ScreenshotTrayPanel.swift:171 | Invalidates rects and updates cursor on press/release, including click without drag. MAC-PENDING: open/closed-hand transitions. |
| M14 | Suppression required an exit event lost during Move | Sources/App/ScreenshotTrayController.swift:397 | At exit suppresses only if pointer actually remains inside restored visible frame. MAC-PENDING: Settings cancel with pointer outside then first entry; cancel inside then leave/reenter. |
| S1 | Corner helper discarded inset | Sources/App/ScreenshotTrayModel.swift:173 | Threads inset into reducible safe-area helper. Linux explicit-30-point and reduced-margin cases pass. |

Checks: Swift 6.4.2 `swiftc -parse` on all four owned Swift files rc=0; same with `-D SELFTEST` rc=0. `bash scripts/linux-check-tray.sh` rc=0, including new ownership/inset cases. `bash scripts/linux-check-clippop.sh` rc=0 (25 checks). `git diff --check` rc=0. Mac runtime, AppKit typecheck, cursor/animation, timer and display topology checks above remain MAC-PENDING.

### Judge 2 Repair A — S2 / S3 (2026-12-17)

| Finding | State | Cause, repair and evidence |
|---|---|---|
| S2 current Position guide | MAC-PENDING | Prior guide claimed the deferred Dock option was exposed. Current guide now lists Lower right, Lower left, Upper right, Upper left, Custom, and explicitly defers Beside Dock. On macOS 26 and 27 confirm these same five choices in Settings and the tray menu. |
| S3 Custom status composition | MAC-PENDING | Card and controller both formatted the same healthy summary. Settings now omits only an identical status, preserving distinct failure/fallback text and the full tooltip. On macOS 26 and 27 check connected Custom names appear once, failure before Settings opens remains visible, unplug/reconnect refreshes fallback/summary, and long text is readable in the tooltip. Exercise both an already-open card and reopening Settings. |
| Repair A Linux checks | PASS | Swift 6.4.2 (/home/viddyslap/.local/swift-6.4.2/usr/bin/swiftc) -parse Sources/App/SettingsWindow.swift rc=0; -parse -D SELFTEST same file rc=0; bash scripts/linux-check-tray.sh rc=0; bash scripts/linux-check-clippop.sh rc=0 (25 checks); git diff --check rc=0. Linux parse does not typecheck or execute AppKit. |

### Judge 2 Repair B — M6, M15–M21 (2026-12-17)

Linux evidence is syntax/model regression evidence only; all AppKit runtime scenarios below remain MAC-PENDING on macOS 26 and 27.

| Finding | Cause | Fix file:line | Proof / remaining verification |
|---|---|---|---|
| M6 | Failure status returned before fallback status | Sources/App/ScreenshotTrayController.swift:31 | MAC-PENDING: fail Custom drop on B, unplug B, verify Settings retains failure AND “Saved display unavailable; using saved position on Main display”; no screens reports no displays. Source composes failure and current topology. |
| M15 | Readable listings never revalidated moving image | Sources/App/ScreenshotTrayController.swift:292 | MAC-PENDING: delete or replace displayed file during Move with readable folder; tick and successful listing clear image/target and redraw neutral tile; exit retires invalid file. |
| M16 | Mouse exit omitted animation cancellation | Sources/App/ScreenshotTrayPanel.swift:147 | Superseded by addendum 4 / round 22: pointer exit preserves the repeating wiggle; session exit stops it. MAC-PENDING. |
| M17 | NSButton nested tracking bypassed canvas press hold | Sources/App/ScreenshotTrayPanel.swift:254 | MAC-PENDING: hold close button, unplug display, release both inside and outside; closeHeld spans capture and entire super tracking loop, release flushes deferred layout. |
| M18 | No frame discarded visibility intent and left moving panel ordered in | Sources/App/ScreenshotTrayController.swift:263 | MAC-PENDING: arrival queued in Move, remove all displays, cancel, reconnect with duration zero; exit orders out tile; presentation retains visibility intent across missing screens and holds; reconnect relayout restores newest image. Also test surviving old image and finite duration. |
| M19 | Elapsed restored deadline returned without expiry after token invalidation | Sources/App/ScreenshotTrayController.swift:273 | MAC-PENDING: cancel at expiry boundary repeatedly; saved deadline checked inside scheduler and elapsed deadline invokes shared expiry immediately; future deadline retains original instant. |
| M20 | Hover and Show latest bypassed display interaction freeze | Sources/App/ScreenshotTrayController.swift:145 | MAC-PENDING: press fallback Custom A before hover delay, reconnect B, invoke Show latest including asynchronous reload completion; enlarge refuses hold, shrink/present defer layout, latest replays only after all holds end. Verify staging/drag/menu and close-button holds too. |
| M21 | Move exit replayed latest after disable or retirement | Sources/App/ScreenshotTrayController.swift:402 | MAC-PENDING: defer latest then disable while moving; exit removes tile and clears pending/latest without presenting. showLatest/present/reload completion also gate enabled; stop, termination and folder retirement explicitly suppress restoration. |

Repair B checks: Swift 6.4.2 `swiftc -parse Sources/App/ScreenshotTrayController.swift Sources/App/ScreenshotTrayPanel.swift` rc=0; same with `-D SELFTEST` rc=0. `bash scripts/linux-check-tray.sh` rc=0; `bash scripts/linux-check-clippop.sh` rc=0 (25 checks); `git diff --check` rc=0. No Mac build, install, AppKit typecheck or runtime claim.


## Slice 10 reducer integration — 2026-12-17 (uncommitted, Linux)

`ScreenshotTrayStateMachine.swift` is the Foundation-only coordination authority.
Its `reduce(state, event)` accepts an explicit clock in each event and returns state
and effects. The controller retains image/file payloads and performs effects through
a serialized event queue, including synchronous Settings callbacks. The panel reports
press/menu/close/other-button/file-gesture holds and keeps only local gesture geometry.
Displayed and pending items, running/paused expiry, move phase, screen availability,
hover callbacks, reload tokens, idle tokens and deferred layout/latest requests belong to
the reducer. Ordinary arrivals under a hold join the pending lane; their lifetime
starts when adopted, keeping the visible frame and captured action target together.

`bash scripts/linux-check-tray.sh` executes **38 named sequences**, **45,242 exhaustive
sequences** (all lengths 0 through 4 over 12 events, from two initial states), and
**2,000 seeded sequences of 24 events**, for **47,280 total sequences**. Every step
asserts item/frame ownership, available presentation screens, one live expiry token,
paused enlargement, move start/end pairing, and coalesced expiry/presentation effects.
The longer runs include current and stale completion tokens and independently held
other mouse buttons. Pure geometry checks cover M29's 72×36 into 36×100 example,
restoring intrinsic size on a larger destination, and hint bounds at all edges.
These checks exercise the production reducer, not an alternate timer/interaction model.
They do not establish AppKit event delivery, drawing, or SDK type correctness.

The table maps every numbered finding to its named sequence in
`scripts/linux-check-tray-state.swift`; existing UI fixes remain in place, with their
real behavior subject to the Mac rows below. M7's reducer sequence checks lifetime
preservation; navigation/scrolling is the existing `SettingsWindow.showTraySettings()`
implementation, not a Foundation-test claim.

| Finding | Where handled |
|---|---|
| M1 | `M1 watcher-off placement` — `scripts/linux-check-tray-state.swift:52` |
| M2 | `M2 Settings origin versus thumbnail` — `scripts/linux-check-tray-state.swift:56` |
| M3 | `M3 preserve moving image` — `scripts/linux-check-tray-state.swift:60` |
| M4 | `M4 full-display ownership` — `scripts/linux-check-tray-state.swift:63` |
| M5 | `M5 Custom hover display` — `scripts/linux-check-tray-state.swift:67` |
| M6 | `M6 failure status and topology` — `scripts/linux-check-tray-state.swift:71` |
| M7 | `M7 settings navigation action leaves lifetime` — `scripts/linux-check-tray-state.swift:76` |
| M8 | `M8 held presentation ownership` — `scripts/linux-check-tray-state.swift:81` |
| M9 | `M9 expired corner fallback remains after reconnect` — `scripts/linux-check-tray-state.swift:86` |
| M10 | `M10 paused lifetime starts on exit` — `scripts/linux-check-tray-state.swift:91` |
| M11 | `M11 enlarged orphan recovers after menu` — `scripts/linux-check-tray-state.swift:95` |
| M12 | `M12 outside other-button cancellation` — `scripts/linux-check-tray-state.swift:99` |
| M13 | `M13 press release armed click` — `scripts/linux-check-tray-state.swift:103` |
| M14 | `M14 outside cancellation permits first hover entry` — `scripts/linux-check-tray-state.swift:107` |
| M15 | `M15 deleted moving file becomes neutral` — `scripts/linux-check-tray-state.swift:110` |
| M16 | `M16 exit stops wiggle` — `scripts/linux-check-tray-state.swift:114` |
| M17 | `M17 close-button tracking freeze` — `scripts/linux-check-tray-state.swift:117` |
| M18 | `M18 move pending zero-screen reconnect` — `scripts/linux-check-tray-state.swift:122` |
| M19 | `M19 deadline elapsed at move exit` — `scripts/linux-check-tray-state.swift:127` |
| M20 | `M20 hover and latest cannot bypass hold` — `scripts/linux-check-tray-state.swift:130` |
| M21 | `M21 disable never restores deferred latest` — `scripts/linux-check-tray-state.swift:136` |
| M22 | `M22 enlarged last-screen removal consumes lifetime` — `scripts/linux-check-tray-state.swift:140` |
| M23 | `M23 screenless arrival supersedes old item` — `scripts/linux-check-tray-state.swift:145` |
| M24 | `M24 menu pending lifetime begins when shown` — `scripts/linux-check-tray-state.swift:150` |
| M25 | `M25 menu Move uses displayed A with pending B` — `scripts/linux-check-tray-state.swift:156` |
| M26 | `M26 every button stops wiggle` — `scripts/linux-check-tray-state.swift:162` |
| M27 | `M27 entry activity and held other-button idle` — `scripts/linux-check-tray-state.swift:165` |
| M28 | `M28 held callback and release do not enlarge` — `scripts/linux-check-tray-state.swift:171` |
| M29 | `M29 fitted inverse small and large destinations` — `scripts/linux-check-tray-state.swift:177` |
| M30 | `M30 unrelated settings while already disabled` — `scripts/linux-check-tray-state.swift:190` |
| M31 | `M31 repeated move lifecycle hint ownership` — `scripts/linux-check-tray-state.swift:194` |

| Additional finding | Where handled |
|---|---|
| S1 | Existing corner inset regression in `scripts/linux-check-tray-main.swift`; explicit caller inset remains honored. |
| S2 | Current-position guide above lists the five shipped options; Beside Dock remains deferred. |
| S3 / S5 | `SettingsWindow.swift` uses the controller's complete status once, with the saved-display summary only as an empty-status fallback; label and tooltip use the same string. |
| S4 | Named `S4 folder retirement suppresses pending restore` sequence; controller sends non-restoring `folderChanged` before changing watcher configuration. |
| S6 | `ScreenshotTrayPanel.setMoving` explicitly removes the old child window before releasing it; M31 repeats complete move lifecycles. |

| Mac acceptance | State | Required evidence on macOS 26 and 27 |
|---|---|---|
| SDK build and public callers | MAC-PENDING | Build with the Mac SDK and SELFTEST; verify `placementStatus`, `trayPlacementStatus`, `VDScreenshotTrayMoveStatus`, `showTraySettings()`, `startTrayMove(on:)` and `placeTrayNow(on:)` integrations. Linux parse does not typecheck AppKit. |
| M1–M7 controls and entry lanes | MAC-PENDING | Watcher-off Position/Place/Reset; Settings screen versus visible thumbnail screen and saved Custom; real image/recording survives entry; Dock-band ownership; pinned-display hover limit; retained failure/fallback; tray-card scroll. |
| M8–M11 / M17–M23 topology and lifetime | MAC-PENDING | Unplug arrival versus pinned display during menu/press/close tracking; expired corner Show latest remains on fallback; enlarged Move entry shrinks without starting expiry; exit starts one presented-item duration; zero screens during enlargement, new admission and pending-move exit; reconnect after full duration must not renew expired previews. Repeat notifications and expiry-boundary exits. |
| M12–M16 / M26–M28 input delivery | MAC-PENDING | Outside clicks of every button reach their target and cancel; cursor transitions; leave then hover reentry after outside cancellation; deletion while moving becomes neutral; session exit/right/middle/button-4 stop wiggle; pointer exit preserves it; pointer entry resets idle; simultaneous other buttons prevent timeout until all release; held entries/callbacks are ignored; release stays small, then leave/reenter waits 0.15 seconds before enlarging (addendum 3). |
| M24 / M25 pending ownership | MAC-PENDING | Menu on A; admit differently shaped B on another screen; wait beyond duration; choose Move before closing menu. A owns frame/actions/validation until exit, B receives a full lifetime when adopted. Delete A while moving; neutral tile until exit. |
| M29 destination geometry | MAC-PENDING | Drag a source-constrained thumbnail to a larger display and a 72×36 thumbnail to a 36×100 synthetic/accessible safe region; committed origin matches drop after rest-size fitting. Ownership uses full display frame; normalization uses visibleFrame. |
| M30 / S4 settings during placement | MAC-PENDING | Begin neutral placement while already disabled; unrelated settings preserve it without starting watcher. True-to-false cancels. Folder changes discard old-folder pending/latest without an intermediate presentation or availability publication. |
| M31 / S6 hint lifetime and bounds | MAC-PENDING | Lower left on leftmost display, drag beyond top/side/bottom and between displays, tiny safe regions. Hint stays within selected visibleFrame and ignores mouse. Repeated entry/exit leaves at most one child hint; none after exit. |
| S5 retained text | MAC-PENDING | Connected Custom failure and absent-display failure show the display/fallback once plus the distinct failure; same complete text in tooltip, including reopening Settings. |
| Gesture/cleanup and presentation regression | MAC-PENDING | Continuous press-to-staging-to-file-drag freeze, file copy/cleanup unchanged, no file drag/clipboard/cleanup from Move, global Esc/permissions, nonactivation, capture exclusion, one-shot 540 ms wiggle and Reduce Motion. Hover timing/size/shrink and post-move suppression. |

Final Linux commands and return codes are recorded after validation below. No Mac
build, signed install, permission change, or live-app test was performed in this slice.

| Final check | Return code | Result |
|---|---|---|
| `mkdir -p /tmp/vdtl` | 0 | Scratch home prepared. |
| `HOME=/tmp/vdtl TMPDIR=/tmp/vdtl bash scripts/linux-check-tray.sh` | 0 | Production reducer, 47,280 sequences, existing tray/paste/folder checks and integration parses. |
| `bash scripts/linux-check-clippop.sh` | 0 | 25 checks. |
| Swift 6.4.2 `swiftc -parse` on all seven touched Swift files | 0 | State machine, controller, panel, tray model, SettingsWindow, both tray check files. |
| Same parse with `-D SELFTEST` | 0 | Same seven files. |
| `git diff --check` | 0 | No whitespace errors. |


| Repair round 5 case | Status | Mac verification required |
| --- | --- | --- |
| M32 | MAC-PENDING | With watcher on A choose B in Settings; Open folder and arrivals use B; choosing B again retains watcher. Linux installed-folder transition case passes. |
| M33 | MAC-PENDING | Place during unfinished staging cancels copy and enters Move; active external drag blocks entry. |
| M34 | MAC-PENDING | Enlarged stationary preview survives unrelated keyboard Settings changes; changed saved position relayouts. |
| M35 | MAC-PENDING | Disable before delayed single click fires; no file opens. Disabled sync resets panel interactions and invalidates click generation. |
| M36 | MAC-PENDING | Leave Cancel move menu open after releasing right button; common-mode idle timer cancels Move and menu at 15 seconds. Held physical mouse button postpones cancellation. |
| M37 | MAC-PENDING | Enter Move while left button already down; inherited drag/up cannot move or commit; fresh down establishes anchors. |
| M38 | MAC-PENDING | Ordinary press, open menu and active external drag past deadline hide on time (base has no gesture guard); Move and enlargement pause expiry. Expiring a preview does not cancel the active copy session or its captured cleanup evidence. Linux revised M38 passes. |
| M39 | MAC-PENDING | Enable watcher during disabled neutral placement; first install and initial scan preserve placement. |
| M40 | MAC-PENDING | Repeated unreadable listing updates status without cancelling neutral placement. |
| S7 | MAC-PENDING | Relative controller lifetimes use systemUptime; early callback rearms remaining interval in Linux case. |

| Case | Status | Required Mac check |
|---|---|---|
| M41 | MAC-PENDING | Enable through a symlink during neutral placement; adopted real path accepts listing and new captures without retiring tile. |
| M42 | MAC-PENDING | Capture in A, disable, choose B, enable; qualifying older-birth arrival in B is admitted. Verify folder status and interactions reset. |
| M43 | MAC-PENDING | Fail listing of established directory: ordinary capture retires even with indefinite duration; neutral placement remains. |
| M44 | MAC-PENDING | Disable/re-enable during external copy drag of old unchanged capture with cleanup enabled; late completion cannot trash original. |
| M47 common-mode visible deadlines | MAC-PENDING | On macOS 26 and 27, open the ordinary thumbnail menu before its five-second deadline and leave it tracking: expiry hides on time. Repeat with hover enlargement/shrink deadlines and Move's 15-second idle deadline; only Move and enlargement pause expiry. An active external drag continues with its captured copy after preview expiry. Expiry and hover one-shots now register in common modes; idle already did. Remaining dispatch delays gate file clicks, cleanup or staging-cache removal, not visible deadlines. |
| Round 11 Move hover simplification | MAC-PENDING | macOS 26/27: enlarge a finite thumbnail, enter Move; shrink immediately, ignore hover throughout. Drop inside with deferred mouse-up (M52): still pointer stays small until leave/reenter. Esc while holding (M53): paused lifetime starts at Esc using the presented-item duration; a running deadline survives unchanged or expires at Esc when elapsed; release never starts or extends either lifetime. Repeat outside cancellation/timeout; pending arrival retains its own full lifetime. |

| Round 14 duration case | Status | Required evidence on macOS 26 and 27 |
|---|---|---|
| M54 / M57 simplified duration edits | MAC-PENDING | Edit duration while armed, dragging and ending with a held button. Shown item and exit retain presented duration/deadline across repeated Move sessions; next presentation uses the remembered edit. Repeat Esc, drop, outside cancellation and timeout, valid/invalid pending arrivals, and elapsed deadline without timer delivery. |
| M53 / M58 exit starts lifetime | MAC-PENDING | Five-second paused entry, edit to ten seconds during Move, Esc at t=2, hold through t=10: deadline t=7, item gone before release; release starts nothing. Original M58 infinite-entry/edit-to-five timeline stays indefinite under addendum 2, rather than expiring: that presented duration cannot yield an expiring item. |
| M59 elapsed held exit | MAC-PENDING | Five-second item at t=0; hold in Move through expiry callback t=5; Esc t=6 expires immediately; edit to ten seconds t=7; release t=10 leaves item gone. |

| Round 15 duration case | Status | Required evidence on macOS 26 and 27 |
|---|---|---|
| M60 / S11 | MAC-PENDING | Infinite item: edit to five seconds during Move, Esc, Move again, Esc; same item stays visible without a deadline. Ten-second item: edit to infinite during Move; exit keeps its original deadline across subsequent Moves; after hover pauses expiry, exit or shrink restarts the item’s ten seconds. A new arrival or Show latest of a hidden item uses the current preference when presented; Show latest of an already visible item preserves its lifetime (M62). Paused five-second item survives six seconds in Move and starts five seconds at exit. |

| Round 16 live duration case | Status | Required evidence on macOS 26 and 27 |
|---|---|---|
| M61a–e | MAC-PENDING | Outside Move, ten seconds edited to infinite at t=2 survives t=10; infinite edited to five seconds at t=2 expires at t=7 (full duration from edit). Same duration notifications do nothing. Edits during armed/dragging/ending Move leave shown item and carried duration unchanged. After Move ends, actual edits apply again and update the carried duration for later Moves. Enlarged live edits keep expiry paused until shrink. |

| Round 20 addendum 3 / M66–M69 / S64 | MAC-PENDING | macOS 26/27: every button press cancels armed hover. Enter during hold, release, stay still: no enlargement. Leave/reenter after release: enlarge only after 0.15 s. M68: 30-second enlarged Lower right on main; middle hold t=2, leave t=3, rest-frame enter t=5, unplug other display t=6, release t=8: shrink, stay small at t=8.15, expire t=38. M69: recover enlarged A t=3, middle hold t=4, B arrives t=5 and leaves folder t=6, release t=8: discard B, stay small at t=8.15, A expires t=33. S64 queued recovery shrink survives ignored hover. Move hover suppression remains unchanged. |
| Round 20 S65 | MAC-PENDING | Start hidden Show latest reload; second explicit request finds invalid file: retire item/token. Restoring file before old completion cannot present it. Watcher-only invalidity still permits fresh completion validation. |

### Round 22 slice 10: repeating Move wiggle (addendum 4)

WIGGLE1 covers entry, pointer crossings, first grab, release/later presses and session exit.
M16 now asserts pointer exit preserves the wiggle and session exit stops it; M26 checks each
button as the first press of a fresh session. These supersede the old one-shot/exit-stop expectations.
The existing CaptureExclusion-registered tray panel owns the transparent backing view and canvas;
no new capture surface or registration site is introduced (F4 stays at ten sites, 21 inventory rows).
MAC-PENDING: menu/Settings/empty Custom entry; centered ±2.5° repeating rotation; first press
and cancellation before deferred startup; Reduce Motion 2 pt accent border; image/recording/neutral
tile unclipped inside 4 pt margin; immediate re-entry and grabs anywhere in the padded panel,
including every margin edge/corner (no click-through); cross-display drop and saved u/v unchanged.
Round 23: seed a noncentral canvas layer anchor; after first press and every Move exit, verify
the press restores the pre-wiggle padded geometry, and exit restores anchorPoint, position,
transform and frame to their pre-Move values (accounting for an
intentional committed panel translation). Verify normal hover resize and capture exclusion on
macOS 26/27.
Round 24 M1: toggle Reduce Motion between Move entry and deferred startup in both directions;
verify the startup's single sample selects either a 2 pt accent border without rotation or
repeating rotation with the ordinary 1 pt border. Cancel before startup: the stale epoch applies
neither cue, and Move exit leaves a 0 pt border. MAC-PENDING.
