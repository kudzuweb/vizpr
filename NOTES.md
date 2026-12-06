# Build notes

## Session state — 2026-07-03 (evening)

**Where we are:** PRs 0–6a merged to `main`. **PR 6b is done and field-tested**,
on branch `pr-6b-cleanup-engine` (unpushed, awaiting Mauria's okay):
- `7d2759c` — first-party QwenTokenizer (all 58 golden cases pass against the
  reference Qwen2Tokenizer) + MLXCleanup on mlx-swift-lm; full live wiring.
- `5fcff20` — engine warms parallelized; dictation no longer gated on warmup
  (single-flight `prepare()` on both engines; sessions await it internally).
- 111 tests / 20 suites green. Dogfood log (2026-07-03 19:07) verified: WYSIWYG
  commit byte-exact, live cleanup rewrote the display in place, a post-commit
  straggler final was correctly dropped by the generation gate.

**What's next (in order):**
1. Mauria's okay → push `pr-6b-cleanup-engine`, open PR, merge.
2. Delete `build/6b-hold/` (its artifacts are all in the repo/bundle now).
3. PR 7 (dev logger, §14): JSONL appender incl. cleanup disposition records
   (`applied|stale|cancelled`) — the designated fix for SmartCleanup's `try?`
   error swallowing. Then PRs 8–12 per PLAN.md.

**Handoff doc:** `HANDOFF.md` (repo root, gitignored) carries the full resume
state, agreements, and solved-problem catalog for a fresh session.

**Key 6b decision (settled with Mauria):** first-party tokenizer, NOT
swift-transformers (links URLSession → fails binary egress scan) and NOT the Rust
swift-tokenizers (plan rejects Rust crates). Research on others' failure modes is
captured — design rules: `unicodeScalars` not `Character` for BPE symbols;
scalar/UTF-16 offsets for special-token slicing (swift-transformers #210/#355);
`NSRegularExpression` compiled once, not Swift `Regex`; expand `(?i:)` to explicit
cases; NFC first; split special tokens before BPE; integer-ID min-heap merge loop;
match the REFERENCE runtime (Qwen's shipped regex is officially buggy), enforced
by the golden corpus.

## PR 8 — Injection (adversarial review, 2026-07-04)

Three review lenses (spec/WYSIWYG, races/pasteboard-security, concurrency/API)
before commit. Real findings fixed in the same PR:

- **Inline 300 ms restore stalled the action loop** (would eat the first
  300 ms of a rapid re-dictation) → restore runs as a tracked child task;
  the NEXT inject awaits it before writing, so back-to-back dictation can't
  defeat the prior restore.
- **CGEvent.post silently no-ops without Accessibility** (false success →
  fallback never tried → restore clobbers the dictation) → postPasteChord
  gates on AXIsProcessTrusted(), untrusted now routes to the fallback.
- **org.nspasteboard conventions**: our write is marked TransientType
  (clipboard managers don't record dictation); concealed clipboard content
  (password managers) is never snapshotted or restored; snapshots skip
  promise-backed and marker types.
- **.privateState event source** so physically-held secondary-chord modifiers
  can't contaminate the synthesized Cmd+V.
- **Cancellation no longer restores EARLY** (app-terminate mid-delay raced
  the target app's paste) — cancelled restore = no restore.
- **Atomic restore claim**: clearContents()-returns-count verify, aborting if
  a writer raced between guard check and claim.
- Layout scan hardening: ASCII-capable input source (CJK input methods),
  withExtendedLifetime (interior-pointer UAF), NoDeadKeysMask (bit vs mask),
  accepts V as well as v, Unmanaged.fromOpaque + bindMemory.
- Spacing memory resets on cancel and secure-input skip; combining-mark
  leaders never get a joiner; secure-input check outranks the empty check.
- Secure-input re-checked between chord failure and the slower fallback.
- Dev log never records text dictated at a password field.

**Manual matrix results (Mauria, 2026-07-04):** TextEdit ✓, VS Code ✓,
browser textarea ✓, password field skip+beep ✓ (beep confirmed audible),
clipboard restore ✓ ("works perfectly"). **Terminal: UNVERIFIED** — the ✓
was inferred from the .injected outcome, but Mauria's pastes targeted the
window running log stream, which doesn't echo tty input; retest at a clean
shell prompt in the PR 9 dogfood. If .injected + no text at a prompt, the
"chord posted but ignored" gap is real and the per-app fallback list
becomes a work item. Dvorak: NOT yet tested —
the one open cell; layout-resolution path is review-hardened, retest
opportunistically or at PR 12. One field catch fixed in-PR: the secure-skip
breadcrumb leaked dictated text into debug.log (now redacted).

**Restore rule (2026-10-21, after two lost dictations):** the prior clipboard
is restored only when the focused element plausibly accepted the paste.
Twice a commit landed with focus on a window with no text field (once
mid-drag of a screenshot): the chord was posted, the outcome was `.injected`,
and the 300 ms restore deleted the only other copy of the text. A paste
cannot be observed, so `FocusedFieldProbe` (Injection/SystemInjectionIO.swift)
makes one read-only AX query of the frontmost app's focused element, off the
main thread, started before the chord so it adds nothing to the commit path.
It counts as text-accepting when the element exposes
`kAXSelectedTextRangeAttribute`, has a settable `kAXValueAttribute`, or has
role text field, text area or combo box. Each AX call is bounded to 150 ms.
- The paste is attempted either way: terminals and Electron apps accept
  pastes while exposing poor AX trees, and a paste into a non-text window is
  harmless. Only the restore changes.
- Unknown counts as not accepting (AX error, no focused element, timeout):
  losing the old clipboard is the cheaper failure.
- When the restore is skipped for this reason the outcome is
  `.injected(usedFallback:clipboard: .keptNoTextField)` and the commit
  handler beeps once so she knows the text is on the clipboard. The setting
  off or concealed clipboard content give `.notCaptured` (no beep, no probe).
- Secure-input skip, the concealed-content rule and the ownership guard are
  unchanged.
- Unverified: the heuristic's accuracy across real apps (no web-content
  editable role exists in the AX headers; web editors are expected to pass
  through `kAXSelectedTextRangeAttribute`).

**Accepted risks (documented, not fixed):**
- "Chord posted but target app ignored it" is undetectable without AX; the
  fallback fires on untrusted/creation-failure only. The PR 8 manual matrix
  (Terminal/Electron) decides whether a per-app fallback list is needed.
- NSAppleScript fallback is synchronous through the first-use Automation TCC
  prompt (freezes the run loop until answered). Rare path; pre-grant during
  onboarding lands with PR 12.
- NSSound.beep can be inaudible (muted alerts); the visible notice is PR 9's.
- Secure-input TOCTOU between probe and HID delivery is inherent; window is
  microseconds on the chord path, re-checked before the fallback.

## Dev-log analysis notes (PR 7, for prompt tuning later)

- **`stale` near a commit timestamp usually means "cancelled, politely":**
  mlx-swift's decode loop can notice cancellation and end its stream
  gracefully instead of throwing, so clean() returns a truncated result and
  the generation gate drops it as `stale` (observed live: gen-9 record,
  2026-07-04 dogfood). True `cancelled` appears when the throw wins the race.
  Either way the result never reached the display.
- Dictation records are the WYSIWYG-lag signal: e.g. injected "we're gonna
  head into it." vs raw flush "we're gonna end the tap." — the engine's
  correction landed just after commit. Feedstock for the PR 9 settle-window/
  felt-experience verdict.

## PR 9 — Overlay (adversarial review, 2026-07-04)

Three lenses (focus/spec, concurrency/lifecycle, rendering/WYSIWYG). Fixed
in-PR: overlay rendered a RECONSTRUCTION of the display string (synthetic
joiner + plain-space draft join) instead of the exact bytes commit injects —
now renders settled + DisplaySnapshot.mutableSuffix verbatim; SettleGate
drains are epoch-keyed (stale drains from cancelled/capped sessions reopened
the quick-tap hole) and a cancelled timeout no longer fires resume; dismiss
fade racing a rapid re-show no longer blanks the new session; post-commit
stragglers can't repaint over dismissal; resting capsule width lives in
SwiftUI (was dead code); tail-follow re-pins on size changes; capsule-shaped
clipping; measurement short-circuits past the cap; window shadow off;
willTerminate unparks the settle waiter. Seam duplication fixed:
filler-tolerant overlap match (uh/um skipped in alignment, single-word match
allowed modulo trailing punctuation), pinned by field-case regressions.

**Second dogfood round (2026-07-05) caught two more, fixed + pinned:**
- **Cleanup context echo (serious):** the 4B model copied the settled-context
  tail into its rewrite; the echo duplicated a settled paragraph on screen AND
  in the commit. Structural fix: SeamMerger.stripContextEcho removes a leading
  echo (≥3 tokens, or the whole context verbatim) before applyCleanup; output
  that is echo-only fails open (live text survives, disposition=failed).
- **Contraction seam miss:** "going to" / "gonna" broke overlap alignment
  (words rendered twice); alignment now expands contractions (gonna/wanna/
  gotta/kinda/sorta/dunno).
- **Known artifact (recorded, not fixed): mid-word seam fragments.** A
  windowed final can cut INSIDE a word ("dict|ation"); the orphan fragment
  glues badly ("Theation", observed committed 2026-07-05). Token alignment
  can't see sub-word splits; candidate fix is fragment-aware gluing at the
  seam. Rare and cosmetic — future seam-tuning item.
- Felt-experience data: first draft appears ~2.5-3 s into a session (VAD arm +
  1.5 s min-tail + decode) — Mauria asks if it can be faster; min-tail is the
  lever, junk-draft risk is the cost → PR 11 tunable. Confirmed-color latency
  (~10 s+) is inherent to the locked sliding-window config; the trust color
  just makes it visible now.

**Accepted risks / deferred:** NSScreen.main is not "the active app's
display" for an LSUIElement app — multi-display placement lands with PR 10's
AX reader (single-display is correct today). Inline settle+restore awaits can
delay a rapid next mic start ~350-650 ms worst case — field-judge before
restructuring. failLoudly's modal can activate the app mid-session (rare,
terminal path). Screen-change mid-session not re-laid-out. `.secondary`
contrast over bright desktops in dark mode — check in dogfood.

**Color revisit (Mauria):** overall palette to be revisited at PR 11; the
intermediate-color trust mechanism itself is approved. The #A16FDF@13% tint
is §15-locked — reopening it there is a deliberate decision, not drift.

## PR 9 design candidate: flush-settle window (Mauria's proposal, 2026-07-04)

Close the WYSIWYG-lag gap by holding commit briefly after release: overlay
stays up, the ASR flush updates the draft (intermediate color), THEN snapshot
and inject. Mechanism: commit awaits session-drained (the PR 7 hook — fires
exactly when flush events are delivered) OR a ~350 ms cap, whichever first.
Measured flush latency after release: 144–212 ms (2026-07-04 dogfood), so
drain wins the race in practice.

- WYSIWYG preserved as displayed==injected; "at stop" becomes "at stop +
  settle" — a §15 amendment to record if adopted (pending Mauria's call).
- Cleanup stays STRICT-CANCEL (unbounded LLM decode; the §15 rejection of a
  cleanup grace period is untouched). The settle applies only to the bounded
  ASR flush.
- Tune with the overlay in PR 9 (timing + intermediate color are one felt
  experience); judge with the dev log's raw-vs-injected gap before/after.
- **Confirmed motivating case (PR 8 field test, 2026-07-04): short
  utterances are LOST today.** Quick tap-speak-release under ~2 s commits
  before the first draft decodes → display empty → `skippedEmpty` → the
  speech vanishes ("Oh hell yeah" ×3; Mauria had to learn "hold the key
  down a little bit longer after I stop talking"). The settle window fixes
  exactly this: commit awaits session drain, the flush populates the
  display, the snapshot is non-empty. This upgrades the settle window from
  accuracy polish to a data-loss fix.
- ADOPTED in principle (Mauria, 2026-07-04): settle may run slightly longer
  than the minimum as long as it never *feels* slow. Her design rationale,
  verbatim intent: the color is the trust contract — her complaint with other
  cleanup apps was "no idea I was proofreading a draft or what was subject to
  change, so I'd send it and then see something I'd have wanted to change."
  Rule for PR 9: anything that can still change MUST be visibly intermediate;
  anything final-colored is guaranteed immutable. Never let text change after
  it reads as final.

## Carried to PR 9 (overlay) from 6b dogfood, 2026-07-03

- **Window-boundary word truncation:** window 1's final arrived as
  "**m** everything…" — the 10 s window split mid-word ("Um" → "m"). Cleanup
  happened to repair it, but the seam itself is the tiny-tail/seam-tuning item
  already parked for PR 9; the dogfood log is fixture material.
- **Raw tail at commit (by design):** trailing live text ("Um see, yeah, um")
  committed uncleaned because commit strictly cancels in-flight cleanup. The
  felt-experience verdict on this (and cleanup latency overall, incl. the 1.7B
  fallback question) is scheduled for PR 9, where display makes it visible.

## Model timeline (Mauria noticed the switch went unmarked)

- **PR 0 + PR 1 setup:** Claude Fable 5.
- **Mid-PR 1 → PR 2 authored (2026-06-13):** switched to Claude Opus 4.8 (1M ctx)
  — "the government shut down fable."
- **PR 2 review → PR 4.5 (2026-07-02/03, "welcome back" stretch):** Fable 5,
  per Mauria's confirmation — the PR 2 second-pass review + fixes, PR 3
  (audio/VAD), the tap-callback crash fix, PR 4 (ASR engine), and PR 4.5 (the
  draft track) were one continuous Fable session.
- **Somewhere around PR 5/6a:** silently became Opus (Mauria's observation,
  2026-07-03). Exact turn undetermined — no marker was emitted, and the model
  can't reliably self-detect mid-session. PR 5 (TokenStream + adversarial
  review) and PR 6a (cleanup seam) are the plausibly-Opus span.
- **2026-07-03 (evening):** Mauria switched back to Fable 5 via /model. Fable
  re-verified the suite (104 tests), reviewed PRs 3–6a fresh (findings below in
  session state), and resumed. Also fixed a handoff error: three 6b artifacts
  had been parked in /tmp (volatile) instead of build/6b-hold — rescued.

## Model authorship handoff

- **PR 0 (latency spike)** and the **initial setup of PR 1** (environment checks,
  signing identity, XcodeGen install, module-folder scaffold) were authored by
  **Claude Fable 5**.
- On **2026-06-13**, mid–PR 1, work transitioned to **Claude Opus 4.8**, which
  took over at the project-definition step: `project.yml`, the app sources
  (`AppDelegate`, `TranscriptLogger`), the build scripts, and all build/test/
  verification work for PR 1 onward.

## PR 2 — HotkeyMonitor (over-invest)

Per the plan, PR 2 got adversarial review before commit. Three independent Opus
reviewers (concurrency/races, fail-open safety, spec conformance) audited the
pure machine, the tap shell, the permission probe, and the tests. Real findings
fixed in the same PR:

- **Use-after-free (critical):** the tap held an unretained pointer to the
  monitor with no `deinit` teardown. Added a `deinit` backstop.
- **Stale edge state (medium):** `tapDisabled`/watchdog re-enable reset the
  machine but not the shell's Fn-edge tracking, so a missed up-event could strand
  `fnDown` true and swallow the next Fn press (globe fires, no dictation).
- **Dropped secondary edge (medium):** `handleFlagsChanged` early-returned after
  the Fn edge, losing a simultaneous secondary-combo edge.
- **False "granted but dead" (medium):** the permission probe reported a
  freshly-granted but idle tap as needing relaunch.

The two edge-tracking bugs lived in the untestable shell, so the fix extracted
the edge logic into a pure `FlagEdgeTracker` with its own unit tests — turning
shell logic the property tests couldn't reach into tested value-type code.

## Hotkey classified by event time, on its own thread (2026-10-23)

Field problem: the first Fn press after launch was sometimes misclassified (a
quick tap read as a hold, or the reverse). `debug.log` on 2026-10-21 at 01:22 and
01:56 EDT shows it. The event tap ran on the main run loop, which a cold
`AVAudioEngine.start()` blocks for about 2 s, so the callback was serviced late;
edges were stamped when they were handled, so a tap whose release was handled
late measured as long. A threshold timer that had already promoted the press to
`holding` also made the late release commit instead of latch.

- The tap source, the threshold timer and the watchdog run on a dedicated
  run-loop thread (`HotkeyRunLoopThread`, named `app.vizpr.hotkey`). The monitor's
  entry points hop onto it. `stop()` waits for teardown, bounded at 2 s, so a
  wedged thread cannot hang a permission flow or app quit. The tap port is shared
  with `isTapHealthy` behind a lock.
- Edges are classified by the event's own timestamp (`EventTimestamp`), which is
  nanoseconds since boot, the same clock as `nowMonotonic()`. The first version
  assumed mach ticks and scaled by the timebase; the first live run showed that
  put every stamp in the future, and the 2026-10-24 field log showed the raw stamp
  within 0.4 ms of uptime in nanoseconds. Commit 5e269ea removes the scaling.
- The stamp is used only if it is non-zero, not in the future, and at most 30 s
  old; otherwise the edge uses handling time, the old behavior. A zero stamp falls
  back even in the first 30 s after boot.
- In `holding`, a release runs the same duration check as in `pressed`, so a
  timer that fired late cannot turn a quick tap into a commit.
- `HotkeyInput.captureFailed` cancels from pressed, holding and latched and is
  inert from idle. `HotkeyMonitor.injectCaptureFailure()` feeds it from the audio
  side; nothing in this branch calls it yet.
- `stop()` clears the shared port on the caller's thread before the teardown is
  queued, and the teardown removes only the tap it stopped. A `start()` after a
  timed-out stop therefore creates a fresh tap that the older teardown leaves
  alone.
- `setSecondaryMask` runs on every settings change. An unchanged mask is now a
  no-op, and a changed one carries over `fnDown`, `secondaryActive` and the
  post-reset baseline state (`FlagEdgeTracker.replacingSecondaryMask`). Before,
  a settings change while Fn was held lost the Fn-up edge and left the session
  stuck.
- Debug builds log `hotkey event stamp:` once per launch, on the first Fn edge,
  with `converted` or `fell back to handling time` and the raw numbers. Numbers
  only, no typed text.

Fail-open invariant, unchanged: `.consume` is emitted only for Fn events. A
packet without an Fn edge is never deleted. A packet with an Fn edge is deleted
whole, including any secondary-combo edge in the same packet; that edge is still
processed by the machine, but the app that would have received it does not see
the packet.

Verification: the 2026-10-24 once-per-launch log line read `converted` on
Mauria's machine. In use on her machine since 2026-10-23 inside a combined dev
build.

Not exercised: `HotkeyMonitor` itself has no tests (the pure pieces do:
`HotkeyStateMachine`, `FlagEdgeTracker`, `EventTimestamp`, `HotkeyRunLoopThread`),
and `VizprTranscriptLogger` is now called from the hotkey thread rather than the
main thread.

## PR 10 — FieldContextReader (field matrix, 2026-07-05)

Matrix passed via JSONL verification: VS Code -> mode=code (surrounding nil,
Electron/AX expected), Terminal -> mode=code WITH real surrounding text (its
buffer is AX-readable), Chrome textarea -> mode=default (surrounding nil),
TextEdit -> default. Fail-soft acceptance held: context-less sessions fully
functional. Multi-display placement untested (single display); pure geometry
is table-tested.

## PR 11 design decisions (Mauria, 2026-07-05)

- **Tint:** keep #A16FDF @13% as the DEFAULT, expose a tint picker in
  Settings. This deliberately amends the §15 lock: the decision becomes
  "lavender default, user-tunable" rather than a fixed constant.
- **Text colors:** the settled/mutable pair is changeable — even derivable
  from the background tint like a theme — but their RATIO is locked: the
  contrast relationship between final and provisional text is the trust
  contract and no theme may collapse it. v1 shape: "System" theme (primary/
  secondary label colors, adaptive) or "Custom" (one base color; settled =
  base, mutable = base at a fixed opacity ratio).

## Inviz mode (Mauria, 2026-07-05 — implemented in PR 11)

No live transcript preview: a small theme-tinted "talking is happening"
pill mid-screen; text appears finalized in place at commit. An EXPLICIT
opt-out of proofread-as-you-speak (§ WYSIWYG's premise) — the pipeline
(settle window, commit snapshot, seams, cleanup) is unchanged; only the
rendering differs. The pill is an 84 by 36 point `PaneSurface` of the active
look, so it takes the look's surface, corner radius, backdrop, light, border,
glow and shadow, with three dots in the look's tint (PR 14, PR 15). It ignores
the look's text, pane and dot fields.

## PR 14 — Looks replace color settings (2026-10-21)

The overlay's appearance is a **look**: a named bundle of surface (`glass` or
`slab`), corner radius, tint, tint strength, text base color, link-to-tint flag,
slab parameters, font design and size, and a word-appearance field reserved for
a later PR. This supersedes the PR 11 tint and text-theme settings and the
six color presets (the PR 11 decisions above still hold for what a look may
change: the settled:mutable ratio stays locked in
`OverlayLook.mutableOpacityRatio` and no look can alter it).

- Two built-ins, Glass (exactly the old defaults) and Slab (dark, with its own
  text color because system label colors turn black in light mode), are
  constants with fixed ids. They are read-only; a user duplicates one to edit
  it. Since 2026-10-26 each also ships as a JSON file (see "Looks as files").
  Since 2026-10-27 there is a third built-in, Liquid Glass (see "A Liquid Glass
  look").
- The user's looks (max 12) are `VizprSettings.looks`, which since 2026-10-26 is
  loaded from the Looks folder and not from `settings.json` (see "Looks as
  files"). `activeLookID` picks the one rendered; an id that matches nothing
  resolves to Glass. Reset keeps the user's looks and returns the active look
  to Glass. The menu bar item "Look: <name>" cycles built-ins then user looks.
- Tint also colors the recording dot and the inviz pill on every surface.

**Loading merges the saved JSON over the defaults (bug fix).** `VizprSettings`
used synthesized `Decodable`, which throws `keyNotFound` for any key missing
from `settings.json`; `SettingsStore.init` answered by falling back to
`.default`. Adding any field therefore silently reset every setting for an
existing user. `SettingsStore` now parses the file, merges it over the encoded
`VizprSettings.default` (`SettingsMerge.merged`, recursing into nested objects
such as a look's `slab`) and decodes the result with plain synthesized
`Codable`. A new field needs no loading code: a file without it takes the
default. Saved `looks` have no default of their own, so each is merged over
`OverlayLook.mergeTemplate`. **A new look field's value in that template must be
its no-visible-change value** (an effect at 0, a feature off, the existing
behavior kept); built-in looks opt into new effects explicitly. Otherwise adding
a field would silently restyle looks Mauria already made.

Tradeoff: a wrong-typed value (`"autoStopSeconds": "soon"`) fails the whole
load. The file is first copied to `settings.json.bad` (replacing an earlier
copy) and defaults take over, so a bad load never destroys the saved settings.

**Migration.** A file with no `looks` key is read as legacy. Each legacy
`colorPresets` entry becomes a glass look (named by its tint hex when it had no
name). If the legacy top-level colors differ from the old defaults (`A16FDF`,
0.13, no text base, unlinked), they become a glass look "My colors", which
becomes active. Migration runs after the merge, from a separate decode of the
legacy keys, and the store saves once when the file carried any, so migrated
look ids stay stable and the legacy keys leave the file. Since 2026-10-26 the
looks this produces are written as look files instead; see "Looks as files".

## Looks as files (2026-10-26)

Each custom look is one JSON file in `~/Library/Application Support/Vizpr/Looks/`,
beside the `Fonts` folder and outside the repo. The folder is the single
constant `LookFiles.folder`. `OverlayLook.glass` and `.slab` stay compiled
constants and the source of truth; `glass.json` and `slab.json` sit beside
`LookFiles.swift`, and a test decodes each and checks it equals its constant.
Since 2026-10-27 `liquid-glass.json` is a third, for `OverlayLook.liquidGlass`.

- **Format.** A file is one `OverlayLook` as the encoder writes it (pretty,
  sorted keys), and a partial file is allowed: it is merged over
  `OverlayLook.mergeTemplate` exactly as a saved look was, so a field the file
  lacks takes its no-visible-change value. `id` and `name` are required and are
  checked on the raw JSON before the merge, because after it a missing id would
  read as Glass's and a missing name as empty.
- **Failure rule.** A file that does not decode, lacks `id` or `name`, uses a
  built-in's id or repeats another file's id is skipped and reported with its
  reason; every other file still loads. A bad look file never touches
  `settings.json` or `settings.json.bad`. Files past the first 12 in name order
  are reported as over the limit and never deleted by the app.
- **File names.** A new look is saved as `<slug of name>.json` (lowercase,
  hyphens, at most 40 characters; `-2`, `-3` on a collision; `look-<8 hex of id>`
  when nothing is left of the name). A file is never renamed: renaming a look
  changes its `name` field only, and the `id` inside identifies it.
- **Order.** Looks are listed and cycled in file-name order (compared without
  the `.json`, so `night.json` precedes `night-copy.json`), not creation order,
  so renaming a look never moves its row. This replaces the creation order that
  the PR 14 list used.
- **Store.** `VizprSettings.looks` is left out of `CodingKeys` and is never
  encoded. `SettingsStore.update` is the one place that writes, deletes (to the
  Trash) and orders look files, comparing old and new looks by id. A change that
  touches only looks does not rewrite `settings.json`. The folder is loaded
  inside `SettingsStore.init`, because the store is built before launch finishes.
  The Appearance pane has Open Looks Folder and Reload Looks, and shows
  unreadable and over-the-limit files from the launch load, and separately the
  looks that could not be saved (gone after a relaunch) and the files that
  could not be moved to the Trash. A Looks path that exists but cannot be
  listed is one unreadable failure; hidden files are skipped.
- **Migration out of `settings.json`.** A non-empty `looks` array, or the looks
  the pre-looks color migration produces, is written as files. First
  `settings.json` is copied to `settings.json.<yyyy-MM-dd-HHmmss>-before-look-files`
  (never overwriting; skipped when an earlier copy has the same bytes). An
  element that cannot be decoded is written to the folder as it is, so the
  loader reports it and nothing is lost. An element whose id matches a file with
  equal content is already migrated and is skipped; with different content (or
  with a built-in's id) it is written under a fresh id as "<name> (from
  settings)". Then the folder is reloaded and every element is checked, and only
  then is the array dropped by one save. Until that succeeds, every save writes
  the original array (or legacy keys) back verbatim, so nothing can drop it; a
  failure shows in the pane and the looks stay visible from `settings.json`.
- **Older builds.** A build from before this change that reads the new
  `settings.json` sees no `looks` key, treats the file as pre-looks, finds no
  legacy keys and creates nothing, so it shows no custom looks and does not
  rewrite the file. If it saves a looks array later, the new build migrates that
  array again by the rules above. Since 2026-10-27 a build from before the
  Liquid Glass look that finds its id as the active look does not know it, and
  falls back to Glass. An older build also ignores a look's `glass` key, so
  editing a clear custom look there rewrites its file without it, and this build
  then loads it as regular.

## PR 15 — Sculptable looks (2026-10-21)

### Rendering

`OverlayLook.style` (`LookStyle`, `Vizpr/Overlay/LookStyle.swift`) holds every
adjustable aspect of a look beyond its surface body, and every field renders on
every surface. Every default is the no-visible-change value, so `.neutral` is
today's Glass and `OverlayLook.mergeTemplate` carries it.

| Group | What it does |
|---|---|
| `fill` | Frost: Glass gets `colorHex` at opacity `frost` over the material (0 is the old Glass); the new `solid` surface fills at `max(frost, 0.05)`. |
| `light` | One transparent layer (`LightLayer`, `PaneLight.metal`) over any surface: edge light, bevel, gloss (still highlight, matte 0 to shiny 1), moving sheen, grain. It draws nothing when all are 0 and ticks only for sheen or grain. |
| `border`, `outerGlow`, `dropShadow` | `PaneEffects`. |
| `pane` | Reading width and text padding. |
| `text` | Font family (system font in the look's design when unset or not installed), weight, line spacing, text glow. |
| `dot` | Recording dot color, size and pulse. |

`SlabStyle` is now only the mesh body. The built-in Slab look carries its old
light and shadow in `style.light` and `style.dropShadow`.

**Glow and shadow draw only outside the pane.** Each is a blurred copy of the
pane shape masked to the region outside the pane shape (`blendMode(.destinationOut)`
in a `compositingGroup`), because a copy left behind see-through glass would
tint its interior. The overlay panel grows on every side by the largest enabled
effect extent (`PaneEffects.margin(for:)`), and the pane's frame inside it does
not move.

**Backdrop.** `style.backdrop` (`BackdropLayer`) is a neutral dimming layer drawn
below the surface, light and border. The fill is both the glass's color and its
blocker, so raising its opacity to quiet busy content behind the pane turns the
glass into tinted plastic. The backdrop blocks without touching the glass: it
is a uniform `colorHex` at `strength` inside the pane, fading to nothing over
`feather` points outside it (a blurred, slightly grown copy of the pane shape,
masked to the outside like glow and shadow). It is off by default, and
`PaneEffects.margin(for:)` includes its reach when enabled.

**Measurement.** `OverlayLook.paneWidth(fitting:)` and `paneHeight(fitting:)` are
the one place that measures: width, padding, font, and line spacing (through
`NSParagraphStyle`) all come from the look, matching how `OverlayView` lays the
text out. The pill is 220 pt wide at rest and grows with the single-line text
width (plus padding and 2 pt of slack) up to the look's pane width; only then
does the text wrap and the pane grow taller. AppKit supplies the line count and
each line is priced at the height SwiftUI gives it, because `boundingRect`
alone runs about a point short per line. The height carries 2 pt of slack
under the last line, so the gap below equals the gap above to within that.
(The first version of the measurement added a whole extra line "so growth leads
the text"; with an accurate per-line height that headroom is no longer
needed.) The text is laid out at the final width and the capsule animates over
it, so it does not re-wrap mid-growth.

**Offscreen renders.** `NSHostingView.cacheDisplay` does not run Metal shader
effects, so the light layer is absent from such frames. `ImageRenderer` runs
them but cannot draw a `ScrollView`.
### Look editor and fonts

The Appearance pane edits every field of `LookStyle` (`Vizpr/Overlay/LookStyle.swift`,
held in `OverlayLook.style`) with sliders, toggles and color pickers, one file
per section in `Vizpr/App/Appearance/`. A live preview pinned above the
controls renders the real `OverlayView` with the active look over a checkerboard
while sample text types itself (`PreviewTranscript`); the typing runs in a
`.task`, so it stops when the tab is left, and closing the Settings window
releases the window and its views. Slider ranges live in `LookRanges` and a
test fails when one drifts from its field's `clamped()` bound.

**Fonts.** `FontLibrary` registers every `.ttf`, `.otf` and `.ttc` in
`Application Support/Vizpr/Fonts` at launch with
`CTFontManagerRegisterFontsForURL(url, .process, &error)`: Vizpr only, never
installed system-wide. A file that is already registered returns error 105
(`alreadyRegistered`), which counts as success. `NSFontManager.availableFontFamilies`
does not list a newly registered family until a later run-loop turn (the
CoreText family list does, at once), so `FontLibrary.families` adds the
families it registered itself. A look stores a family name in
`style.text.fontFamily`; nil is the system font in the look's `fontDesign`.

## Draggable overlay (Mauria, 2026-10-21)

**Focus invariant.** The overlay panel never takes keyboard focus and never
activates Vizpr: `PreviewPanel` is `.nonactivatingPanel` and `canBecomeKey` and
`canBecomeMain` return false. Click-through was dropped on purpose so the pane
can be dragged, so a click on the pane now lands on the pane and not on the app
behind it. The transparent stage around the pane takes clicks too.

**Dragging.** `DragHostingView` (`Vizpr/Overlay/DragHostingView.swift`) answers
every hit inside the panel and calls `PreviewPanel.drag(with:)`, which runs
`performDrag(with:)` and reports the new frame through `onDragEnd`.

**Placement (§13).** The pane is anchored by its bottom-center, stored as
fractions (`OverlayAnchor`, 0...1) of the display's visible frame, so a position
survives a resolution change. A nil anchor is the old lower-center
(0.5, 0.25). The pane grows upward from the anchor; its maximum height is the
smaller of half the screen and the distance from the anchor to the top of the
screen minus `OverlayLayout.topInset`, and its horizontal position is held
inside the screen. The effects margin wraps the pane and does not move it.
`OverlayLayout.anchor(forPaneFrame:)` is the inverse and pulls a frame dragged
partly off-screen back on.

**Persistence.** `VizprSettings.overlayAnchors` maps a display's UUID
(`NSScreen.displayUUID`, from `CGDisplayCreateUUIDFromDisplayID`) to its anchor.
The target screen is still chosen as before (the display holding the focused
window); that display's anchor positions the pane. Dropping the pane on another
display saves the anchor for that display. The inviz pill sits in the same
stage, so it follows the same anchor. The menu item "Reset Overlay Position"
clears every anchor.

## Target app indicator (Mauria, 2026-10-22)

The overlay shows the frontmost app's icon, and its name when asked, so it is
clear where the text will land (twice, dictation went to a window with no text
field). `VizprSettings.targetAppDisplay` is `off`, `icon` (the default) or
`iconAndName`, a global behavior outside the looks.

**Tracking.** `TargetApp` (`Vizpr/Overlay/TargetApp.swift`) observes
`NSWorkspace.didActivateApplicationNotification` from `OverlayController.show`
until `dismiss`, so focus moving mid-dictation moves the icon, because that is
where the commit now injects. Vizpr itself never replaces the target: its
Settings window in front keeps the last other app.

**Placement.** On the resting pill and the expanded pane the icon (24 pt)
is tucked into the top-left corner: it hangs 5 pt outside the pill's left and
top edges (`TargetAppMetrics.cornerOverhang`), whatever the corner radius, so
the 19 pt inside the pill sit within a point of the pane's default 18 pt
horizontal padding and the icon never covers the first line of text. It overlays the pill outside the
clip, so it changes neither the pill's size nor the text column.
`OverlayLook.panelMargin` is the larger of the glow/shadow reach and the
icon's overhang, and the panel, the view and
`dragEnded` all use it. With `iconAndName` the resting pill shows the name
(11 pt, the look's mutable style) inside the pill, starting just past the icon;
the expanded pane shows the icon only, because there is no room beside wrapped
text. The recording dot stays at the bottom left. The inviz pill (84 x 36) is
too small for the icon, so it keeps the badge outside its left edge (20 pt
icon, 6 pt gap, name when asked). Opacity is 0.85. Sizes live in
`TargetAppMetrics`.

**Margin.** Only inviz mode reserves `sideInset` on both sides of the pane for
the badge beside the pill, so the badge is not clipped and the pill stays
centered where it was; resting and expanded panels have no side inset.
`dragEnded` subtracts the same inset when it reads the pane's frame, so the
pane, not the badge, is what the anchor positions. Toggling inviz re-places
the panel.

## Audio capture off the main thread, and the silent-mic check (2026-10-23)

A cold `AVAudioEngine.start()` blocked the main thread for about 2 s, which also
stalled the hotkey event tap. Capture start, stop and failover now run on one
serial queue owned by `CaptureEngineController`, which takes an engine factory
so its ordering is unit-tested with fake engines.

- `CaptureSource.start()/stop()` are not `@MainActor`. `stop()` returns at once
  and bumps a generation counter; a start or failover requested under an older
  generation does nothing when it reaches the queue, and a stop queued behind a
  start tears that start's engine down. No stop can leave a live engine for a
  cancelled session.
- The silent-microphone failover never fired as intended: it read the raw peak
  at chunk 5, but the tap measured the peak only every 8th buffer, so the peak
  read 0 on every route, including the built-in mic. The tap now measures every
  buffer. `SilentRouteDecision` fails over only when at least 1.3 s of measured
  audio (frames / hardware sample rate) is exactly zero, the route is positively
  identified as non-built-in, and no attempt was made. An unidentifiable input
  device does not trigger it.
- The failover builds and prepares the replacement engine before touching the
  running one, and returns `FailoverResult` (`switched`, `unchanged`, `lost`).
  `AudioPipeline.onCaptureFailure` fires when `source.start()` throws or a
  failover is `lost`. `AppDelegate` connects it to the hotkey: it beeps and
  calls `HotkeyMonitor.injectCaptureFailure()`, which cancels the session.
- Debug builds log `main stall Nms` when the main run loop is blocked over
  100 ms (`MainStallProbe`).

Known gaps, left as they are: a tap buffer with no `floatChannelData` is not
measured, so the stop-time silent-session notice would report silence while the
failover never fires; and an input device that disappears mid-session ends capture without a failover.
Not exercised on hardware: a real cold start, a second microphone, an AirPods
route.

## Future directions (Mauria, 2026-07-05 — recorded, not scheduled)

1. **Verbatim mode:** "I should be able to talk casually and have it show up
   how I said it, just like I can type it that way." Cleanup/normalization
   (and ASR inverse-normalization: gonna→going to, spoken numbers→digits)
   should be suppressible. Relates to §14's cleanup on/off toggle but goes
   further — verbatim fidelity is partly model behavior, so it needs its own
   design pass. The seam matcher's contraction expansion is ALIGNMENT-only
   (never rewrites surface forms) and stays regardless.
2. **PR 13 — optimization pass (post-PR-12):** bird's-eye latency audit of
   the whole harness once feature-complete. Constraints: MODEL-AGNOSTIC and
   ACCURACY-PRESERVING — "the fastest VTT harness for whatever model gets
   dropped in," fastest WITHOUT losing accuracy (speed gains that cost
   transcription quality are rejected): pipeline overhead,
   decode scheduling, draft cadence, settle timing, engine-swap cost — never
   model-specific tricks. Feedstock already exists: the dev JSONL timings and
   the PR 0 spike harness.
3. **Context-dependent vocabularies / "code switching" (Mauria,
   2026-07-05):** different dictionaries may work better in different
   contexts; switching between named vocabulary sets — eventually
   automatically (per-app, per-mode) — could be a signature dictation
   feature. **Hierarchical, not flat (Mauria's refinement): a GLOBAL
   dictionary plus context-specific ones, with definitions movable/
   propagatable between levels — "like a global claude.md and
   project-level, but for how to interpret speech in context."**
   **Refined design (Mauria): three layers with an indirection —
   (1) global, (2) named generic buckets the user creates ("coding",
   "casual", "professional email"), (3) app -> bucket assignments.**
   Dictionaries belong to CONTEXTS, not apps; apps are assigned to a
   context to inherit its dictionary. Resolution: global + assigned
   bucket, bucket wins conflicts. PR 11 ships the storage + per-session
   resolution (bundle id from FieldContextReader picks the bucket);
   bucket-management/propagation UI grows over time. **Plus manual
   override: hotkey CYCLING between dictionaries (Mauria) — resolution
   order is manual override > app assignment > global-only; a cycle
   chord rotates buckets (incl. back to automatic). Plus STYLE RULES per
   bucket (Mauria): buckets are full context profiles — casual = no
   caps, professional email = proper punctuation + expanded contractions
   — injected into the cleanup prompt when active (global rules +
   bucket rules, bucket last). Caveat recorded: prompt-enforced
   (best-effort on a 4B) and only where cleanup runs; a per-bucket
   "always clean" flag is the future lever for aggressive restyling.**
4. **Mistake-driven vocabulary capture (Mauria, 2026-07-07):** an easier
   way to add vocab from mistakes actually experienced, rather than typing
   entries cold. Shape TBD (she explicitly deferred designing it until the
   app is finished) — the dev JSONL's raw-vs-injected pairs are the obvious
   feedstock, and the injector's post-injection edit capture idea (parked
   in the plan) is adjacent.
5. **Preflight-edit toggle:** optionally edit the transcript before injection
   (hold at the overlay, edit, then commit). Motivating case: TUIs — can't
   select-and-delete in a terminal input line, only backspace. Interacts
   carefully with WYSIWYG (an edited preview is still displayed==injected)
   and with the overlay's non-activating panel (an editable field needs key
   focus — likely a separate activating edit window summoned on demand).
   Adjacent to the plan's parked "post-injection edit capture" idea.

## PR 13 — latency audit (2026-07-09, from the PR 12 dogfood log + code read)

Constraints (Mauria): MODEL-AGNOSTIC, ACCURACY-PRESERVING. Harness speed
only; anything trading transcription quality is rejected.

Measured budget, Fn-down → first preview (~2.1 s observed against a user
who starts speaking immediately; she waited ~0.4 s):

| Segment | Cost | Verdict |
|---|---|---|
| Fn-down → startDictation action | ~0 (fires at keyDown) | already optimal |
| action → capture start begins | ~245 ms | FIX: synchronous AX field read + session begins run BEFORE the pipeline starts; reorder so capture starts first, AX/overlay follow concurrently |
| capture setup (engine build, route query) | ~218 ms | PARTIAL: AVCaptureDevice.default device-name lookup is dev-log-only decoration on the hot path — move off. Engine build cost is real |
| engine.start() (HAL spin-up) | ~74 ms | leave (keeping the mic hot is a privacy non-starter) |
| speech → first draft | draftMinTailMs floor (1.5 s default) | leave — user lever, quality-bound (sub-1.5 s tails decode junk, field-observed) |
| draft refresh cadence | fixed 1 s + decode inline in the audio pump | DONE in PR 13: the cadence is adaptive with a 500 ms floor (a decode starts when the previous finishes and 500 ms of new audio has arrived), and decoding is decoupled from ingestion. Same decoder, same tail = accuracy unchanged |
| commit → inject | ~170 ms observed (settle window worked) | already good |
| engine swap (Models pane) | pipeline rebuild + warm | rare; acceptable |

*(2026-10-25: draftMinTailMs is no longer a user lever; it is a constant in
`Tuning.swift`. See "Tuning values and single defaults".)*

Also: before PR 13 the dev JSONL carried no timings (the "feedstock" claim
in Future Directions was wrong). PR 13 adds session timing marks to the
dictation record (DICT_DEV_LOG builds only), so every dogfood measures
itself. Each `t_*` field is integer milliseconds since the startDictation
action, or `null` when the mark never happened: `t_capture_ms` (first audio
chunk), `t_speech_onset_ms` (first VAD speech start), `t_first_draft_ms`
(first draft reaches the tracker), `t_first_preview_ms` (first non-empty
display snapshot rendered), `t_first_settled_ms` (first snapshot with
non-empty settled text, added by windows by pause), `t_commit_ms` (commit action received) and
`t_injected_ms` (inject returned). `draft_count` counts drafts;
`draft_interval_mean_ms` and `draft_interval_max_ms` give the gaps between
consecutive drafts, `null` below two drafts. Baseline to beat: first preview
~1.6 s after speech onset, cadence ~1 s, commit→inject ~170 ms.

## PR 12 — entitlement cross-check (recorded per acceptance)

Every entitlement traced to the API that requires it; every capability the
app uses traced to its consent mechanism. Checked 2026-07-09 against HEAD.

| Key | Required by | Where in code |
|---|---|---|
| `com.apple.security.device.audio-input` | AVAudioEngine mic input under Hardened Runtime | `MicrophoneCapture` (AudioCapture.swift) |
| `com.apple.security.automation.apple-events` | NSAppleScript → System Events under Hardened Runtime | `SystemInjectionIO.fallbackPaste` (§12.6) |

NOT entitlements (TCC prompts, identity-bound): Accessibility (event tap +
read-only AX), Input Monitoring (conditional, tap creation), Microphone
(prompt on first capture), Automation (prompt per target app, pre-granted at
hotkey readiness — see below). Zero exception entitlements: no
library-validation disable, no JIT, no unsigned-memory, no sandbox (the tap,
synthetic paste chord, and AX reads are incompatible with App Sandbox).

**Spec deviation, recorded:** PLAN §PR-12 said "`audio-input` and nothing
else", but it also ships §12.6's AppleScript fallback, which Hardened Runtime
blocks without `automation.apple-events` — the entitlement list was
incomplete, not the code wrong. "Written against actual API usage" is the
governing clause. Also amended (agreed earlier): NO notarization / Developer
ID — signed with the free Apple Development identity, distribution is
build-it-yourself; the "Gatekeeper on a clean machine" acceptance is waived
accordingly.

**Automation pre-grant (PR 12, from PR 8 accepted-risks):** the fallback's
first NSAppleScript use raised the Automation prompt synchronously
mid-injection. `preGrantAutomationIfNeeded` now fires an innocuous System
Events no-op ONCE at hotkey readiness (the moment the user just finished
granting), so the prompt lands at a consent moment, not under dictated text.
UserDefaults-flagged; TCC remembers a decline, we never re-ask.

**Dvorak: CLOSED as accepted-untested (Mauria, 2026-07-09):** "I'm never
testing the Dvorak keyboard. That's just not gonna happen." The PR 8 matrix
cell is closed, not deferred. Confidence rests on the code path, not field
proof: keyCodeForV scans the ASCII-capable layout's translation table (unit-
tested), and the AppleScript fallback types layout-independently. If a Dvorak
user ever reports a mis-paste, that report is the field test.

**Egress scan interpretation:** "target zero findings" cannot be literal for
the linked binary — FluidAudio links statically and its never-invoked
download code imports URLSession and carries endpoint URLs. The scan is
therefore: stage 1 first-party source = literal zero; stage 2 binary =
every network symbol/URL must match scripts/egress-allowlist.txt (each entry
annotated with provenance), so anything NEW fails. The download paths are
runtime-disarmed (`DownloadUtils.enforceOffline = true` at launch, checked as
a precondition in `FluidAudioASR.prepare` before any model API).

## Trigger reassignment (Mauria, 2026-07-07 — designed-in, deliberate follow-up)

"I guess you should be able to reassign the trigger too. I like Fn but maybe
other people want other button. especially vim guys."

Deliberately NOT shipped in the PR 11 hotkey slice. The fail-open invariant
("consume a keystroke ONLY if it's our trigger") is written specifically
around Fn's flagsChanged behavior — Fn arrives as a modifier-flag transition,
not a keyDown, so the current HotkeyStateMachine never has to decide whether
to swallow a character-producing key. Reassignment to an arbitrary key (or a
modifier chord as primary) means parameterizing that state machine, and the
property tests that pin fail-open (`HotkeyStateMachineTests`) must be
regenerated around the parameterized trigger, not just extended. **Do NOT
rush this one** — a wrong trigger match eats user keystrokes system-wide.

Plan when it lands:
1. Parameterize `HotkeyStateMachine` over a trigger descriptor (flag-based
   like Fn, chord-based like the secondary, or plain-keycode).
2. Modifier-mask triggers first (Right-Option, Right-Command, Globe) — same
   flagsChanged shape as Fn, smallest step, covers most "other button" asks.
3. Plain-keycode triggers (the vim ask) last: these require keyDown
   consumption and a new class of fail-open property tests (never swallow a
   key that ISN'T the trigger; always swallow one that IS; secure-input and
   tap-timeout behavior re-proven).

Already provisioned NOW so the settings format is stable:
`VizprSettings.primaryTrigger: String = "fn"` — reserved field, decode-clamps
to "fn" until the machine is parameterized. The Behavior pane displays the
binding read-only with a "Trigger reassignment is coming." caption.

## Carried forward to PR 11 (Settings)

3. **Clipboard-keep toggle (Mauria, PR 8 field test):** "a setting where you
   can have the transcript stay in the clipboard for pasting." Already
   provisioned: §14 lists a clipboard-restore toggle and
   `TextInjector.restoreEnabled` is the wired flag — the pane just exposes
   it (restore ON = clipboard comes back; OFF = transcript stays).


From the second-pass review of PR 2 (Fable, 2026-07-02) — two menu/UX nits that
belong with the Settings work rather than the hotkey PR:

1. **Menu label wrong when capability is ready but the monitor isn't started**:
   `refreshMenu` falls through to "Grant Accessibility…" even though clicking it
   just calls `start()`. Needs a distinct "Enable hotkey" label/state.
2. **Menu goes stale on external grant**: capability is only re-evaluated at
   launch and after menu actions. If the user grants Accessibility directly in
   System Settings, the menu keeps showing the grant item until clicked. Fix
   with `NSMenuDelegate.menuNeedsUpdate` (re-evaluate on menu open) when the
   menu is rebuilt for Settings.

## Carried into PR 5 (TokenStream) from draft-track field testing

- Draft/final seam dedup: finals can start mid-phrase (leading commas, word
  overlap with adjacent drafts). PLAN already assigns seam tolerance to
  TokenStream; the field logs from 2026-07-03 are good fixture material.
- Tiny-tail draft suppression: the first draft of a fresh window decodes <2 s
  of audio and can be junk. Consider a minimum-tail threshold (~1.5 s) before
  emitting drafts — tune where display consequences are visible.
- Post-commit stragglers: the engine's flush emits a last draft/final after
  commit; TokenStream's generation checks must drop these (they arrive after
  the snapshot).

## Test runs no longer write the dev log (2026-10-25)

The test host is the Debug app, so suites with fake engines (AudioPipelineTests,
FluidAudioASRTests) appended their traffic to `~/Documents/dictation-dev/debug.log`
and `transcripts.jsonl`. Under tests, `VizprDevLogDirectory` now points both
writers at `vizpr-tests-<pid>` in the temporary directory, and the existing
"dev transcript log target:" line says where. Production paths are unchanged.

`VizprTranscriptLogger.note` is also called from several threads, and each call
opened, seeked and wrote the file unserialized: two callers at the same instant
sought to the same end offset and one line overwrote the other (a `window:` line
and an `asr final` line never both landed). A lock now wraps the open-write-close;
the call stays synchronous so a caller's next line follows its own previous one.

## Tail integrity at commit (2026-10-25)

At commit, the gray tail draft the user proofread used to be replaced by
FluidAudio's end-of-stream flush, which decodes the same audio differently:
it splits the unconfirmed tail at 10 s window boundaries, decodes the last
fragment with no right context, and hands sub-threshold windows to an
un-gated draft path. Two field cases from `debug.log`:

- **Words lost, 2026-10-24T00:17:17Z.** The last draft read "...logging so you
  can look"; the flush emitted finals "...so you." and "."; the injected text
  ended "so you." The session was 11.26 s with no confirmation, so the flush
  decoded [0, 10 s) and then [8 s, 11.26 s) as separate windows.
- **Words invented, 2026-10-24T18:18:50Z.** The last real final was "...in the
  CLI." (confidence 0.99), the VAD reported probability 0.00 from chunk 388
  on, and tail drafts read "So it's uh yeah." After `audio stream ended` the
  flush emitted a draft ". to spend half of my", which was injected and
  confirmed by Mauria as a hallucination.

Decisions:

- **The tail's final text is a draft-style decode.** On end of input,
  `FluidAudioASR` closes drafts, awaits the draft task, calls the manager's
  `cancel()` (not `finish()`, which is the flush), awaits the update stream,
  then decodes everything past the confirmed boundary once with the same
  no-context batch decoder the drafts use and emits it as `.finalized`. The
  commit range is capped at 15 s (`ASRConstants.maxModelSamples`), wider than
  the 12 s draft cap, because `cancel()` drops a window decode still in
  flight and, for the session's first window, nothing else covers its first
  seconds. The decode is fresh every time: the last draft plan rarely ends at
  the final sample, so reusing a finished draft would be the rare path.
- **Every sliding-window update is finalized.** The manager advances its
  window whether or not a decode met the 0.80 threshold and overwrites the
  volatile text on the next update, so an unconfirmed window's text had no
  later chance to appear. Its confidence travels with the event and
  SmartCleanup's 0.85 gate sends weak text to cleanup. The boundary stays
  `windowsProcessed x 10 s`, without the 2 s right context: the tail
  re-decodes that 2 s and `SeamMerger` trims the repeat, while a boundary
  past it would cut words straddling the window's audio end.
- **Late work from a finished session is ignored.** `AudioPipeline.stop()`
  clears its session task at once, so a new `transcribe` can begin while the
  previous one still finishes. `beginSession()` returns a session number and
  every actor call the finishing task makes carries it and does nothing once
  it has moved on. The guard is at the engine level only: a window the old
  session delivers late still reaches its own stream and `TokenStream`, which
  is the pipeline-level follow-up.
- **The ASR no longer hears long silence.** `SpeechGate` sits between the VAD
  and the engine in `AudioPipeline`. While the VAD reports speech it forwards
  audio; otherwise it holds the latest 1 s (pre-roll, because a soft onset
  often scores under the 0.85 trigger on its first 256 ms chunk). Until the
  VAD first triggers the hold is 4 s, so a quiet utterance it missed is not
  lost. At the end of the stream the hold is released only when the session
  never triggered or a batch still in the hold completed a chunk scoring at
  least 0.5 while the gate was already inactive (the batch that flips the gate
  to inactive never counts, and a flagged batch trimmed out of the hold no
  longer counts). The detector keeps
  `speechActive` true for 0.75 s after speech stops, so about 1 s of trailing
  audio is forwarded; before this change the engine received the whole 6 s
  auto-stop silence.
- **Subscribe to updates before streaming.** The manager builds its update
  continuation when the stream is built, so subscribing before
  `startStreaming` means a quick tap's `cancel()` always finishes it.

- **Settle cap default is 500 ms (was 350).** The commit now waits for one
  tail decode of up to 15 s, and a cap below the decode time commits the last
  draft and drops the decode, losing the last second of speech in the cases
  this change exists to fix. Rule: 2 x p90(15 s decode) + 100 ms, rounded up
  to 50 ms, clamped to 350-1000, where the 2 covers a draft decode still
  running when the input ends plus the commit decode behind it on the
  `AsrManager` actor. Batch decode of the bundled model, 10 runs each after a
  warm-up, 2026-10-25:

  | Clip | p50 | p90 |
  |---|---|---|
  | 3 s | 113.2 ms | 115.8 ms |
  | 6 s | 122.9 ms | 125.9 ms |
  | 12 s | 142.9 ms | 150.0 ms |
  | 15 s | 174.1 ms | 180.6 ms |

  Saved settings replace defaults on load: Mauria's persisted `settleCapMs`
  of 350 overrides the new 500 default. The worst case, a running draft decode
  plus the commit decode, is about 360 ms at p90, so she should set the Commit
  settle cap slider to 500 in Settings.
  *(2026-10-25, later: the setting and its slider are gone; the cap is
  `Tuning.settleCapMs`. See "Tuning values and single defaults".)*
  Each commit writes `settle: drained|capped after N ms` and
  `commit tail: decoded N ms over M samples` (or `commit tail: empty N ms over
  M samples` when the decode returned no text) to the dev log, which show how
  often the cap fires.

Measuring it: `python3 -I scripts/tail-integrity-report.py
~/Documents/dictation-dev/debug.log` reads the dev log and prints, over
committed sessions, how many had a draft after `audio stream ended`, how many
committed text ending in two words no pre-commit draft showed, how many lost
the last draft's final two words at commit, and, among sessions under 10 s,
how many had an `asr final` logged after the COMMIT record (its text missed
the injected snapshot). A late draft can be harmless when it finished after
`audio stream ended` but before the engine closed drafts, since it lands
before the settle. The matching is rough (a
re-decode that changes a word counts as both a loss and an invention), so the
counts are upper bounds. Baseline on the 2026-10-25 log, before this change:
37 of 107 committed sessions had a late draft, 4 had an invented tail, 4 had
a lost tail, and 0 of 60 short sessions had a final after the injected
snapshot. The same command
after a week of use gives the comparison.

Live validation, 2026-10-25, six checks on Mauria's machine: a quick tap; an
11 s utterance; a release on a word, where the commit decode added "and now no
worries", which the last draft lacked; a pause followed by one word; auto-stop,
with nothing invented; and Escape, which injected nothing. In every case the
injected text matched or extended the last draft, and the settle wait was
released by drain in 131 to 203 ms.

One seam duplication was observed at 2026-10-25T19:26Z. A window's text ended
"pushes are." because its audio ended mid-word at 12 s. The tail decode, which
has no left context, heard "are ready" as "already", and the text-based seam
trim could not match the two, so both stayed. This is deferred to the follow-up
that cuts windows by token timing and gives the tail decode left context.

Known limits:

- The settle cap can still fire before the commit decode finishes; the last
  draft is then committed and the decode dropped, as before.
- An unconfirmed tail longer than 15 s loses its front. That needs a window
  decode more than 3 s late, which the field cadence does not show.
- A quiet utterance the VAD never triggers on is decoded only from the last
  4 s of the session and shows no live draft while it is spoken.
- Soft speech inside a long pause that never reaches 0.5 probability is
  dropped (11 of 3,173 sampled chunks were inactive while scoring 0.3-0.85).

## Windows by pause (2026-10-25)

FluidAudio's sliding window confirmed a 10 s window after 2 s of further
audio, so the first final text landed at about 12 s and every 10 s after it.
Windows were cut on a clock, so a cut landed mid-word about half the time; the
window kept its 2 s of right context, the next decode heard those words again,
and a text match was the only thing stopping a duplicate. Field case,
`debug.log` 2026-10-25T19:26Z: the window's text ended "pushes are." because
its audio ended at 12 s in the middle of "ready", the tail decode heard "are
ready" as "already" with no words before it, the match failed, and the
injected text read "whatever pushes are. whatever pushes already."

The app now owns its windows: a window closes at each pause the VAD reports,
and every decode is cut by token timing, so no decode repeats another's words.
This replaces the sliding-window decisions in "Tail integrity at commit" (the
window boundary, the seam trim, cancelling the manager); its other decisions
stand. The decisions, by step:

- **The engine's input carries pause marks.** `TranscriptionEngine.transcribe`
  takes `AsyncStream<AudioInput>`, where `AudioInput` is `.samples([Float])` or
  `.pause`.
  `AudioPipeline` yields `.pause` after the gate's batches for a
  capture batch whose VAD updates contain a `speechEnd` event, one per event.
  The mark carries no position: the gate forwards about 1 s of audio after
  speech stops and then nothing, so the engine's own sample count when the
  mark arrives is the pause. The VAD still never decides commits; a mark only
  lets the engine close a window. *(2026-10-27: `.samples` also carries `soft`,
  and a soft span after a speech end is forwarded until it closes, ending at
  its own `.pause`; see "Speech that resumes soon after a pause is kept".)*

- **The engine owns its windows.** `SlidingWindowAsrManager` is gone; the
  batch `AsrManager` does every decode, in one decode task per session.
  `WindowTracker` (renamed from `DraftTailTracker`) plans three kinds of
  decode, each over a range that starts 2 s before its window for acoustic
  context:
  - *pause*: the last `.pause` mark closes a window from the confirmed
    boundary to the mark, if it follows at least 0.5 s of unconfirmed audio. A
    shorter pause is dropped, not deferred.
  - *forced*: 12 s of unconfirmed audio without a pause closes a window of
    10 s, decoded to 12 s so the cut can land between words. The forced check
    runs first, so a pause window never covers more than 12 s of unconfirmed
    audio plus context, which keeps every decode under FluidAudio's 240,000
    sample single-pass limit.
  - *commit*: as on tail integrity, with the 2 s of context and the cut.
- **Words are cut by token timing, not matched by text.** `TimedCut` groups a
  decode's `tokenTimings` into words (a word starts at a token whose text
  starts with a space; a punctuation piece stays with its word) and keeps the
  words whose first token starts inside the window. The text is rebuilt by
  joining the kept tokens. A forced window is cut at the midpoint of the widest
  gap between words that lies inside 9 to 11 s after the boundary; with no such
  gap it cuts at the first word starting at or after 10 s, else at 10 s.
- **Where the boundary moves.** A forced window confirms through the end of
  its last kept word: a word it omitted at its edge is decoded whole by the
  next window, and a word it kept starts before the boundary, so the next
  window drops it. A pause window confirms through the pause, because the
  silence between its last word and the pause was heard and yielded nothing;
  leaving it unconfirmed would make every dictation that ends after a pause
  run a commit decode over context plus silence. A window that kept no word
  (an empty cut) confirms through its end, or a forced window would plan again
  on every wake. A failed decode confirms nothing and emits nothing: a forced
  window is retried on the next wake, and a pause window, whose pause is
  consumed, leaves its audio in the tail for the next window or the commit
  decode.
- **A pause pending when the input ends is not run.** The commit decode covers
  everything past the boundary, so planning stops when the input ends and one
  decode replaces a window plus the commit decode behind it.
- **Draft de-duplication restarts at each window.** The engine suppressed a
  draft equal to the previous one; that memory now clears at each confirm, so
  a phrase repeated in the next window is not hidden.
- **Timings.** Each window logs one line, numbers only:
  `window: pause|forced, decoded N ms, cut M samples`.

- **Seam merging no longer matches words.** Finals do not repeat each other's
  words, so `SeamMerger.trimOverlap` is removed and `appendix(context:new:)`
  keeps only its punctuation and spacing rules. A phrase repeated across two
  finals ("I really" / "really mean it") is kept. The filler and contraction
  tables stay because `stripContextEcho` aligns a cleanup rewrite with its
  settled context through them: cleanup drops fillers and may expand
  contractions when it copies the context.

- **Text turns white when its cleanup resolves.** Finalized text used to
  settle only when two more sentences arrived. Now the cleanup launched for the
  live region's current generation settles the complete sentences of the live
  region when it resolves, and a trailing sentence fragment stays live, so a
  pause mid-sentence never settles half a sentence before the sentence-end
  cleanup sees the whole. Resolution means: the rewrite applied
  (`applyCleanup` settles the prefix of what it wrote), the cleanup failed
  (including an echo-only rewrite), the gate skipped cleanup, or cleanup is
  off (the last two through `resolveLive(generation:)`). A skip while another
  cleanup is in flight settles nothing at that moment, so an earlier
  low-confidence span keeps its cleanup, and the refusal is retried when the
  running cleanups finish if the generation is still current; a result for an older generation settles nothing;
  commit is unchanged (strict cancel, the display is committed as shown).
  The two-sentence rule stays as `settledSentenceBacklog`, so text still
  settles when cleanups keep going stale under fast speech.
- **The space before the next final goes with the settled text.** When a
  resolution settles all of live, the next final's leading space is appended
  to settled, not live. Cleanup returns trimmed text, so a space left at the
  front of live would be lost when cleanup rewrites it, and the display would
  read "Hello there.Next one".
- **`launchCleanup` hands its operation its own id.** A failed cleanup resolves
  the live region from inside its own task, which is still registered; the id
  lets it stop counting itself as in flight.
- **The "Settle window" setting is gone.** `settleSentences` leaves
  `VizprSettings` and the Behavior tab; an old `settings.json` that has the
  key still loads, because decoding ignores unknown keys. Cleanup latency on the
  bundled model with an empty context (10 runs after a warm run, 2026-10-25):
  one 13-word sentence p50 680 ms, p90 689 ms; two sentences (27 words) p50
  1,024 ms, p90 1,032 ms; three sentences (41 words) p50 1,348 ms, p90
  1,370 ms. Text therefore turns white about 0.7 to 1.4 s after a window's
  cleanup starts.
  *(2026-10-25, later: an old file now also drops the key on its next load.
  See "Tuning values and single defaults".)*

- **The dictation record measures settling.** `t_first_settled_ms` is the
  time from the startDictation action to the first snapshot whose settled text
  is non-empty, next to `t_first_preview_ms`. Dev-log builds only.

Known limits:

- A VAD `speechEnd` needs 0.75 s of silence, so a window closes only at a real
  pause. Text turns final no sooner than 0.75 s after the pause plus the
  decode; speech with no pauses waits for the forced 10 s window.
- White text waits for cleanup, so the lag after a pause is the cleanup time
  above; the two-sentence backstop bounds it while cleanup lags.
- A forced window cuts on the clock, at the widest gap between words near
  10 s. Two decodes can place the same word's start a frame or more apart
  (FluidAudio's emission-delay correction is a median shift, not a per-token
  alignment). Confirming through the end of the last kept word makes the next
  window the one that decides any word the previous one omitted. A word the
  earlier window kept, even truncated, starts before the boundary and is
  dropped by the next window; only a word the earlier window omitted is
  recovered.
- A decode can stamp a word's start a frame or more before its true position.
  Live (2026-10-25T20:40Z), speech resumed 50 ms after a pause mark and the
  first word was stamped before the boundary and dropped as context. A window
  or commit decode whose cut starts at a pause (or the session's start)
  therefore keeps words starting up to 0.25 s before the boundary
  (`WindowTracker.pauseStartToleranceSamples`). That is safe because the
  0.75 s of audio before a pause scored as silence, so no word of the previous
  window can start inside it. A forced boundary is the end of the previous
  window's last kept word, inside speech, so its tolerance is 0.
- The decode task is single, so a confirm delays the next draft refresh by one
  decode, about 150 ms.
- A pause pending when the input ends is not run as a window; the commit
  decode covers it. A pause less than 0.5 s past a forced window's cut is
  cleared with it; a pause further past survives and closes the next window.

## Tuning values and single defaults (2026-10-25)

The two development levers, the commit settle cap and the draft minimum tail,
are no longer settings. They are `Tuning.settleCapMs` (500) and
`Tuning.draftMinTailMs` (1500) in `Vizpr/App/Tuning.swift`, each with the rule
it comes from. Change one there and every consumer follows: `AppDelegate`
reads the cap at each commit, and `FluidAudioASR` derives its first-draft
sample count from the draft minimum. Their two Behavior sliders are gone. An
old `settings.json` that still carries `settleCapMs`, `draftMinTailMs` or
`settleSentences` loads normally and sheds those keys on that load
(`VizprSettings.removedKeys`).

The rule from here on: a tuning value lives in `Tuning.swift`, a user choice
lives in `VizprSettings`, and every default is written once. The hold
threshold, the secondary chord and the auto-stop timeout have their default
only in the `VizprSettings` field; `HotkeyStateMachine`, `HotkeyMonitor` and
`AudioPipeline` take them as required arguments, and `AppDelegate` builds the
monitor and the pipeline from the loaded store. `WindowTracker`'s
`minTailSamples` is required too. The hold-threshold and auto-stop clamp
ranges are `VizprSettings.holdThresholdRangeMs` and `autoStopRangeSeconds`,
used by `clamped()` and by the sliders.

## Plain display names for settings (2026-10-25)

Every remaining control in the Behavior and Models panes now says what it does
in a full phrase, for example "Hold the hotkey this long for push-to-talk" with
the caption "A shorter tap keeps listening until you press again." The hold
threshold's wording says "the hotkey" because it governs the secondary chord
as well as Fn, and "press again" because any next press of either key commits.
The auto-stop wording says "hands-free mode" because auto-stop is ignored while
a key is held. The names are proposals to rename later; the keys and the saved
file are unchanged.

## Save the last session's audio (2026-10-25)

Debug builds keep the last dictation session's audio in memory
(`LastSessionAudio`, capped at 15 minutes per buffer) as two streams: `raw`,
everything the microphone delivered, and `gated`, exactly what the speech gate
let through to the engine. The status menu item "Save Last Session's Audio…" is
enabled once that session has drained, and writes `<yyyyMMdd-HHmmss>-raw.wav`
and `<yyyyMMdd-HHmmss>-gated.wav` (session start time; 16-bit mono, 16 kHz) to
`audio/` inside the dev-log folder, reveals them in Finder, and logs both paths
and durations. Under tests the folder is the per-run temporary one.

Reading a lost ending: if the words are in the raw file but not the gated one,
the gate dropped them; if they are in both, the decoder lost them, and the
gated file is the exact input to re-run it on. Only the last session is kept,
and nothing is saved until the menu item is used. A session committed at a
password field has its audio discarded at commit, so it cannot be saved. The
whole feature is `DICT_DEV_LOG` only, including the WAV encoder (`WAVFile`) and
its byte-level test.
## Dev-log marks for the latency measurement (2026-10-26)

Debug builds only, all under `DICT_DEV_LOG`. These are the marks the 2026-10-25
latency measurement could not take. No dictated text is logged that was not
logged before.

`debug.log` lines:

| Change | Detail |
|---|---|
| Millisecond timestamps | Every line starts `2026-10-25T05:24:00.123Z` instead of whole seconds. The JSONL record `timestamp` fields stay at whole seconds; join a record to its lines through `session_id`. |
| `[s:<id>]` prefix | While a dictation session is open, every line carries `[s:<8 hex characters>] ` after the timestamp. The id opens before the `hotkey action: startDictation` line and closes after the session's drain and record write. A line written between sessions has no prefix. When a commit's settle wait is capped, the next session can start before the previous one drains. The previous session's remaining lines (`commit tail:`, `asr final`, `audio stream ended`) then carry the new id, and the log gets one line, `session <old> still open; later lines may belong to it`, written with the old id at the moment of the swap. |
| `build: <id> <Debug or Release>` | Written at launch with the `dev transcript log target:` line. `<id>` is `VIZPR_BUILD_ID`, which `scripts/run-dev.sh` sets to the short commit, with a `-dirty` suffix when the tree has uncommitted changes, and passes through `open --env`; it is `unknown` when the app is launched any other way. |
| `asr model ready in <ms> ms`, `cleanup model ready in <ms> ms` | Written beside the existing `asr engine prepared` and `cleanup engine prepared` lines. Milliseconds run from the logger's first use, which is the first statement of launch. |
| No process-start line | `ProcessInfo` has no process start time; reading it takes `sysctl`, so the planned `launch: logger ready` line is omitted. |

Dictation record (`type: dictation`), always present, `null` when the mark never happened:

| Field | Meaning |
|---|---|
| `session_id` | The same id as the log prefix. |
| `t_final_asr_ms` | Milliseconds from session start to the last finalized token event delivered, taken before the hop into the tracker. |
| `t_cleanup_done_ms` | Milliseconds to the last cleanup of the session that completed (applied, stale or failed) before the dictation record was written. A cleanup cancelled by the commit is excluded; it appears as a `cancelled` cleanup record. |
| `audio_ms` | Captured samples from the capture loop divided by the sample rate. |
| `first_settled_window` | `pause`, `forced` or `commit`: the kind of the last final delivered at or before the first settled text rendered. It is the nearest final before the mark, not a proven cause, because settled text can also follow a cleanup or a sentence closing. |

Cleanup record (`type: cleanup`), omitted when unknown:

| Field | Meaning |
|---|---|
| `session_id` | The session that had started most recently when the cleanup was queued, so a cleanup resolving after its drain keeps its own session. |
| `enqueued_ms`, `started_ms` | Milliseconds from session start to when the cleanup was queued and to when its cleanup task began. The two differ only by task scheduling. Waiting for the model, which another cleanup's prompt pre-fill holds exclusively, happens after `started_ms` and is inside `duration_ms`. |
| `first_token_ms` | Milliseconds from session start to when the model's first chunk arrived. Model wait plus pre-fill is `first_token_ms - started_ms`; decode is `duration_ms` minus that. Absent when the cleanup produced no result (failed or cancelled). |

`scripts/tail-integrity-report.py` strips the optional milliseconds and the `[s:<id>] `
prefix when it parses a line. Any other reader of `debug.log` that slices a fixed
column for the timestamp needs the same change.

## A commit-cancelled cleanup is logged as cancelled (2026-10-25)

`MLXCleanup.clean` now checks for cancellation after the generation stream ends. A
cleanup cancelled by the commit used to return its empty text, which `SmartCleanup`
reported as a `failed` record with "output was context echo only". It is now a
`cancelled` record. Nothing on screen changes. Dev-log counts from before this
change count these cancellations as failures: 23 of the 24 such failures in the
2026-10-25 logs.

## A Liquid Glass look (2026-10-27)

Mauria asked for a "real Liquid Glass effect" among the looks. The 26.2 SDK
exposes `glassEffect(_:in:)` with `Glass.regular`, `.clear` and `.identity`,
plus `.tint(_:)` and `.interactive(_:)`; there is no control over blur,
refraction or thickness, so the variant is the only glass knob a look can have.

- **The variant.** `LookStyle.glass.variant` (`GlassStyle`, `regular` or
  `clear`, default `regular`) picks the `Glass` the glass surface draws. The
  default is the no-visible-change value, so every existing look renders as
  before. `interactive` is not exposed (the overlay takes no clicks) and neither
  is `identity` (the solid surface already means no glass). An unknown variant
  fails that one look file under the per-file rule. Other surfaces ignore the
  field. Below macOS 26 the variant is ignored and the HUD-material fallback
  renders as before. `LookStyle.clamped()` rebuilds the style field by field, so
  it carries `glass` explicitly, and a test pins that `clear` survives it. The
  Surface section of the Appearance pane has a Glass picker for glass looks.
- **The rim.** `LookStyle.glass.rim` (`GlassStyle`, 0...1, default 0) draws the
  thin specular edge native glass has: a 1.2 pt white stroke inside the pane
  shape, a diagonal gradient from the top left (opacity `rim`) through the
  middle (`rim * 0.15`) to the bottom right (`rim * 0.6`), over the glass and
  frost. 0 draws nothing, so every existing look renders as before, and a file
  with no `rim` key loads as 0 through the merge template. It draws on the
  macOS 26 glass and on the older fallback, and on the glass surface only.
  `GlassStyle.clamped()` bounds it and `LookStyle.clamped()` calls it. The
  Surface section has a "Rim light" slider for glass looks.
- **The built-in.** Liquid Glass (id `6B1E5A4C-0D2F-4C8E-9A57-3F1B7D20A003`)
  follows Glass and Slab in the list and the menu cycle. Surface glass, variant
  clear, rim 0.45, no frost, no tint, a black backdrop at 0.25 with no feather (the
  dimming layer the docs pair with `.clear`, kept inside the pane), medium text
  weight, and text base `F2EEF8` because system label colors turn black in light
  mode. Tuned by eye on 2026-12-05 against the system's own glass: the first
  proposal (tint 0.06, backdrop 0.30 with an 18 pt feather) read dark and muddy
  beside it, with a dark halo outside the pane, while bare clear glass matched
  it. At a 0.10 dim with regular weight, text edges read soft next to terminal
  text: light text on the lighter glass has too little contrast. Moving the text
  to its own window above the glass did not sharpen it, so the glass does not
  alter the text; the 0.25 dim and medium weight restore the contrast. A custom look file that
  reuses the id is skipped by the built-in shadow rule. Inviz follows the look
  through `PaneSurface` with no change.
- **Reduce Transparency.** `GlassSurface` reads
  `accessibilityReduceTransparency`; while it is on, clear draws as regular,
  which the system already adapts. An opaque fallback fill was ruled out: with
  the default fill color it puts black system text on a near-black pane in light
  mode. Looks on the regular variant render as before with the setting on or off.
- **How it was compared.** A standalone panel configured like `PreviewPanel`
  drew candidate glass panes over a photo, a white field and dark windows, beside
  a system alert's glass. Making the panel key changed nothing, so the non-key
  overlay renders the same glass as an active window.

## Tap safety: give up a refused tap, quit when the bundle disappears (2026-10-27)

**Incident.** On 2026-10-27 a Debug Vizpr whose bundle had been deleted while it
ran blocked the keyboard for eight minutes. The tap is an active `defaultTap`, so
keystrokes pass through Vizpr and are re-posted on its behalf. Once the
executable was gone, `tccd` could not resolve the process to a path
(`proc_pidpath_audittoken() failed ... No such file or directory`), and from
02:55:43 WindowServer refused Vizpr's events ("Sender is prohibited from
synthesizing events"). The tap timed out 17 times; each time the callback and the
2 s watchdog re-enabled it at once, so input flowed only in the instants between
(the two keyDowns delivered in eight minutes landed in the same millisecond as the
first two timeout log lines). The hotkey thread stayed healthy, and `isTapHealthy`
reported healthy throughout. Evidence: `debug.log` and the unified log for
02:40 to 03:15 CDT.

**Rule 1: a tap the system keeps disabling is given up.** `TapDisablePolicy`
(pure) counts timeout disables in a sliding window: `Tuning.tapDisableLimit` (3)
inside `Tuning.tapDisableWindowSeconds` (30). The counter is fed at exactly two
sites in `HotkeyMonitor`, the callback's `.tapDisabledByTimeout` case and the
watchdog's found-dead branch, both through `recoverFromTimeout`; never from
`stop()`, a suspend, or `.tapDisabledByUserInput` (secure input, which re-enables
without counting). At the limit the monitor:

1. disables the tap and clears the shared port at once (inside the callback, where
   invalidating the port could be unsafe), which frees input;
2. queues the rest of the teardown on the hotkey thread's next pass, which also
   cancels any session;
3. latches. `start()` returns false and creates nothing until `resetGiveUp()`.

Only the menu's `Restart Hotkey` item clears the latch. `applySettings` (every
settings change, including an overlay drag), `grantAccessibility` and
`startHotkeyIfPermitted` never do, because they call `start()` with no intent to
re-arm. `AppDelegate` shows a notice on give-up and, while given up, the menu
shows the notice and `Restart Hotkey` in place of `Grant Accessibility…`.
`isTapHealthy` is false once given up. Each counted disable logs its running
count (unified log, and the dev log in Debug). Against the incident log the rule
gives up at 02:55:54.6, eleven seconds after the refusals began. In normal use the
dev log shows at most one disable per launch window.

**Rule 2: quit when the app's own files disappear.**

| Part | Behavior |
|---|---|
| Launch check | First in `applicationDidFinishLaunching`, before any audio pipeline or tap. `proc_pidpath(getpid())` must resolve and name the same file as `Bundle.main.executableURL` by device and inode (not by path string, which differs through a symlinked folder); `default.metallib`, `Models` and `mlx-swift_Cmlx.bundle` must exist under `Contents/Resources`. A failure calls `failLoudly` and returns, so a test host never installs the tap. The pure function is `BundleIdentity.firstFailure`. |
| While running | `BundleWatcher` on its own queue: a vnode watch on the executable for delete or rename (primary; catches an atomic replace, where `proc_pidpath` keeps answering) and a 2 s `proc_pidpath` poll. Renaming the whole bundle fires neither, correctly, because the identity stays resolvable. An in-place rebuild of a running Debug app replaces the executable and quits that instance; that is intended. |
| Shutdown | In order: arm `_exit(EXIT_FAILURE)` at 5 s on its own queue (`_exit`, not `exit`, which runs atexit handlers and C++ destructors that can block on a lock a wedged thread holds); log the reason; disable the tap, latch, and queue its teardown on the hotkey thread, signalling a semaphore. If that signals within 1 s the `_exit` moves out to 60 s and the alert shows on main (dismissing it terminates). If not, the hotkey thread is wedged: the 5 s `_exit` stands and no alert is shown. Terminating covers the audio pipeline (`applicationWillTerminate`). |
| Test host | The tap is torn down but nothing quits, matching `failLoudly`. |

**Not covered.** The gave-up path and the hotkey-thread teardown need a live tap
and are untested; `docs/manual-hotkey-tests.md` lists the hand checks. The
`BundleWatcher` logic was exercised in a harness with no tap (delete, atomic
replace, whole-bundle rename), not in Vizpr itself.

**Next.** Option 3 of the investigation: put only the events that must be
consumed (flagsChanged) on the active tap and move keyDown to a second,
listen-only tap, so a wedged active tap cannot block typing. It rewrites the tap
setup that PR #27 (`hotkey-trigger`) also changes, so it is built after #27
merges. If #27 merges second, the rebase keeps #27's `edges.reset(isKeyDown:)` in
`reEnableTap` and its `keyUp` in the mask, and must confirm `setSuspended` does
not feed the disable counter.

## Speech that resumes soon after a pause is kept (2026-10-27)

On 2026-10-26 a second sentence spoken after a short pause never reached the
engine. Replay of the saved raw audio reproduces the gated file's length to
0.01 s. The VAD's `triggered` state fires again only on a chunk scoring 0.85 or
more, and this microphone scored the second sentence's chunks 0.31, 0.66, 0.49,
0.64, 0.35, 0.16 (chunks 28 to 33). The gate forwards nothing while the VAD is
untriggered. Its held-speech flag (0.5) marked two chunks, but the hold keeps
only 1 s after a trigger, so those batches were trimmed before the session
ended. Level cannot tell this speech from the room: the speech chunks had rms
0.0080 to 0.0086 against noise at 0.0066 to 0.0107.

The fix has two parts:

- **A lower re-onset threshold for a window after each speech end.**
  `SpeechGate` opens a *soft span* when, within `Tuning.reonsetWindowMs` (3,000 ms
  of captured audio, counted from the batch that flipped the gate to inactive),
  a completed chunk scores at least `Tuning.reonsetProbability` (0.6). The held
  batches and the opening batch are released in order. The span forwards until
  `Tuning.softCloseChunks` (3) consecutive completed chunks score under 0.5; the
  batch completing the third is forwarded, then the gate reports a close, which
  `AudioPipeline` turns into a `.pause`, so the soft span is its own pause
  window. Nothing restarts the window and a soft span never opens one, so noise
  cannot chain windows; a span that closes inside the window may re-open. The
  flipping batch cannot open a span. A real VAD activation turns a soft span
  into ordinary active audio.
- **A confidence bar on audio only the lower threshold let in.** Every batch
  the gate forwards carries `soft` (`AudioInput.samples([Float], soft: Bool)`).
  `FluidAudioASR` records the soft batches as absolute sample runs
  (`SoftRuns`, merged when contiguous, trimmed with the buffer). A final whose
  cut span `[cutStart, cutEnd)` lies inside one run (the 2 s of left context
  and the start tolerance are not part of the span), and a draft whose range
  does, keeps its text only at `Tuning.softSpeechMinConfidence` (0.8) or more.
  A final that mixes soft and ordinary audio is judged as before. A dropped
  final is an empty cut: the window still advances and nothing re-decodes it.
  The engine also publishes an empty draft for that window id, so a draft
  already on screen cannot reach `TokenStream.commit()`, which returns settled
  + live + draft. A dropped commit final yields the same empty draft directly
  before the stream finishes, because `emitTailDraft` refuses after
  `closeDecoding`. No entirely soft audio under the bar reaches the return
  value of `TokenStream.commit()` by a final, a draft or a capped settle.
  `end()` flags the batches it releases soft once the session has triggered, so
  a trailing flagged word that decodes under 0.8 is now dropped.

The bar is the noise guard, and the threshold is not: 25 of 360 logged inactive
chunks (6.9%) scored 0.6 or more, so false soft opens are routine. Inside a
soft span the bar never removes a word the previous build kept, because that
audio never reached the engine. The one exception is the `end()` release
above. Breath is guarded only by the bar.

Constants, with their evidence in `Tuning.swift`:

| Constant | Value | Margin or count |
|---|---|---|
| `reonsetProbability` | 0.6 | Room noise peaked at 0.37 (0.23 margin); the speech chunks that open it scored 0.66 and 0.64 (0.04 to 0.06). First move if a soft resumption is missed: 0.55. |
| `reonsetWindowMs` | 3,000 | One observation: the first qualifying chunk ended 0.77 s after the flip. False opens scale with the length. |
| `softSpeechMinConfidence` | 0.8 | Speech slices decoded at 0.944 and 0.962, noise slices at 0.10 to 0.51; 9 of 583 logged finals (1.5%) and 5 of 178 finals of three words or fewer (2.8%) are under 0.80. |
| `softCloseChunks` | 3 | About 0.77 s, matching the VAD's 0.75 s minimum silence. On the recorded sequence it closes on chunk 34 (8.70 s), past the last word at 8.56 s; two would close at 8.50 s and clip it. |

Replay of `20261026-151336-raw.wav` through the shipped gate: ordinary audio
0.00 to 6.60 s, then a soft span from 6.60 to 8.80 s (opened by chunk 29, closed
by chunk 34, one pause), 100% of the second sentence's words (6.96 to 8.56 s)
forwarded, 8.80 s of 9.48 s in all.

Dev log (Debug builds, numbers only): `gate: soft open (chunk N, prob 0.xx)`,
`gate: soft close (chunk N)`, and for each entirely soft final `soft speech:
kept (N samples)` or `soft speech: dropped (conf 0.xx, N samples)`. Drafts are
not logged.

Known limits:

- FluidAudio's `tempEndSample` clears only on a 0.85 chunk, so a long sentence
  scored entirely between 0.4 and 0.84 can still be cut after 0.75 s. Not fixed
  here.
- The auto-stop watchdog observes only the VAD's state
  (`AudioPipeline.swift`), so soft speech continuing past the timeout after the
  last real trigger is cut by auto-stop. That speech was lost before this change.
- If the decode task is busy for the whole soft span, `WindowTracker.notePause`
  overwrites the pending pause and the window is mixed: today's behavior plus
  some noise audio.
- A dropped forced window confirms through its cut, so a word straddling the
  cut is lost as a fragment in the next window. Soft spans of 12 s are rare.
- The constants rest on one session on one microphone.

Live check: dictate a sentence, pause briefly and say a short second one, and
confirm both land; sit silent until auto-stop and confirm nothing invented
appears; dictate a sentence, take an audible breath, stay silent to auto-stop,
and confirm nothing is added.

## The looks engine moved to Vizpr/Looks (2026-10-27)

The looks engine moved out of `Vizpr/Overlay/` into `Vizpr/Looks/` with no
behavior change: `OverlayLook`, `LookStyle`, `SlabStyle`, `LookFiles`,
`PaneSurface`, `PaneEffects`, `LightLayer`, `PaneLight.metal`, `SlabSurface`,
`BackdropLayer` and `Color+Hex`, plus the built-in look files in
`Vizpr/Looks/BuiltIn/`. Earlier entries above still give the old `Vizpr/Overlay/`
paths. `VizprSettings.sanitizeHex` and `VizprSettings.mutableOpacityRatio` became
`OverlayLook.sanitizeHex` and `OverlayLook.mutableOpacityRatio`, so the model and
drawing code's only inputs from the app are `OverlayLayout.restingSize` and
`TargetAppMetrics.cornerOverhang`. `LookFiles` also uses `StorageRoot.url`,
`VizprSettings.maxLooks`, `SettingsMerge.merged` and the Debug dev logger. The
authoring guide is `Vizpr/Looks/README.md`;
`project.yml` excludes it from the app bundle, while the three JSON files stay in
the bundle's `Resources`.

## Environment prerequisites discovered

- **Metal Toolchain** is required to build the mlx-swift dependency (it compiles
  Metal kernels). Install once with `xcodebuild -downloadComponent MetalToolchain`.
  This is a one-time dev-toolchain component (like Xcode itself), not part of the
  project's SPM resolve or app build, and not runtime network egress.
- Keychain needed Apple's **WWDR G3 intermediate** certificate imported before the
  free Apple Development identity validated for code signing.

## App icon and menu-bar icon (2026-12-05)

The master artwork is `design/icon/app-icon.svg` (1024 canvas, rounded square inset by 100, Apple's macOS grid) and `Vizpr/Assets.xcassets/MenuBarIcon.imageset/menu-bar-icon.svg` (18 pt, black on transparent, used directly as the vector asset). `scripts/render-icons.sh` renders the app-icon SVG with headless Chrome into the ten PNGs of `Vizpr/Assets.xcassets/AppIcon.appiconset`; rerun it after editing the app-icon master and commit the result. `project.yml` sets `ASSETCATALOG_COMPILER_APPICON_NAME` and `CFBundleIconName` to `AppIcon`.

The menu-bar icon is a single vector asset marked as a template image, so AppKit tints it for light and dark menu bars. `MenuBarIcon.image()` (`Vizpr/App/MenuBarIcon.swift`) sets it to 18x18 points and falls back to the `mic` SF Symbol, logging an error, if the asset is missing: a status item with no image cannot be clicked, and the menu would be unreachable.

## Launch at login (2026-12-05)

The Behavior pane's "Launch at login" toggle (`LaunchAtLoginRow`, `Vizpr/App/LaunchAtLoginRow.swift`) wraps `SMAppService.mainApp` through `LoginItem` (`Vizpr/App/LoginItem.swift`). The system's registration is the only state: nothing is stored in `settings.json` or `SettingsStore`, and the toggle re-reads the status when the pane appears, after every change and whenever Vizpr becomes active, so it follows System Settings → General → Login Items. `LoginItemDisplay` turns the status and last error into what the row shows: `.requiresApproval` reads as on with an "Open Login Items Settings" button, and the system's launch-denied error is not shown on top of it. A failed register or unregister reverts the toggle and shows the error under it.

When the status is `.requiresApproval` (the user turned the item off in System Settings, or macOS has not approved it yet), the toggle shows off and a caption offers a button that calls `SMAppService.openSystemSettingsLoginItems()`.

macOS registers the bundle at its current location. A rebuilt Debug app in `build/` may need the toggle flipped off and on again; a copy in `/Applications` is stable. `LoginItemTests` run against a fake `LoginItemService` and never call the real `register()`.

## Dock icon while Settings is open (2026-12-05)

Vizpr still launches menu-bar-only (`LSUIElement: true`, `.accessory` at launch). `SettingsWindowController.show` switches the activation policy to `.regular` before activating, so the app has a Dock icon and a Cmd-Tab entry while the Settings window is open and the window is easy to find. `windowClosed()` switches back to `.accessory` and calls `NSApp.hide(nil)`, so focus returns to the previous app instead of leaving Vizpr frontmost with no window. `show` also installs a standard main menu (`MainMenu.make()`: Vizpr, Edit, Window, all responder-chain actions) the first time, because the app otherwise has none and AppKit routes Cmd-C/V/X/A/Z/W/Q in the Settings text fields through the main menu. There is no unit test for the policy change: it needs a real `NSWindow` and the shared `NSApplication`, and a test would only restate the two calls.
