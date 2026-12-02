# Changelog

## 1.8.1 — 2026-12-03

- Creating an unnamed folder in a specified location uses the next available Finder-style name.
- Opening, renaming, reading, or deleting a missing explicit path reports the missing item.

## 1.8.0 — 2026-12-03

- Local Qwen models now run directly in Hira through the bundled llama.cpp runtime.
- Download, cancel, or delete models in Conversation settings. Downloads are verified before use.

## 1.7.0 — 2026-12-02

- Added on-device dictation with an audio-reactive voice beam in the command field.
- Replaced thinking spinners with Thinking Orbs and reorganized Settings into a grouped sidebar with liquid switches.

## 1.6.1 — 2026-12-02

- Resume a dismissed chat within five seconds. After that, the draft and transcript clear. Basic context and saved memories remain available.
- The README demonstrates moving receipt files and undoing the operation through the command panel.

## 1.6.0 — 2026-12-01

- Compact chat keeps a fixed height and scrolls as messages arrive.
- Name recall checks the user’s introductions in the current conversation and explicitly saved names.
- Choose Apple Intelligence, Codex CLI, Claude CLI, or locally downloaded Qwen models in Conversation settings.

## 1.5.0 — 2026-12-01

- Recolored the existing app icon in burgundy and smoky gray.
- Scroll back through the current chat in either panel size. Type “new chat” to start fresh.
- Save local facts with “remember that …”, review them in Conversation settings, or ask “what do you remember?”
- Quit a named running app directly with “close” or “quit”. Hira checks whether the app actually exited.

## 1.4.2 — 2026-12-01

- Use a single native Liquid Glass edge around the command panel.
- Dismiss the panel when clicking outside it.

## 1.4.1 — 2026-12-01

- List open apps directly from macOS.
- Expand the command window into a larger reading area.
- Adjust command window transparency in Settings → Appearance.

## 1.4.0 — 2026-12-01

- Added on-demand active-window descriptions and commands targeting the current window.
- Isolated planner repairs, reduced visual prompt size, and added context overflow recovery.
- Renewed the UI deadline on verified progress.

## 1.3.6 — 2026-12-01

The command field, accessibility label, and menu bar tooltip now say “Ask Hira”.

## 1.3.5 — 2026-12-01

- Hide the input prompt while typing.
- Move or copy folder contents into a named new folder, with clarification and Undo.

## 1.3.4 — 2026-11-30

The command surface uses a subtle monochrome edge, a softer caret and spinner, and plain thinking status text.

## 1.3.3 — 2026-11-30

- Added an Apple silicon disk image and a ready-to-run app ZIP.
- Raised the maximum number of actionable controls and read-only elements in a UI observation while preserving focused-control priority and the model context limit.

## 1.3.2 — 2026-10-12

The first public source release includes:

- Transaction-owned file recovery, configurable retention and launch reconciliation.
- Storage measurements and recovery cleanup controls.
- Central validation of entities proposed by the interaction router.
- Improved deterministic command phrasing and conversational referents.
- Auxiliary-window activation policy and command-surface visual refinements.

Publication preparation adds reproducible ad-hoc build/test scripts, shared
acceptance-fixture scheme, GitHub Actions, MIT licensing, security/contribution
guidance, genuine documentation captures, and exclusion of local generated data.
The audit also fixes Undo returning an invalid list index after metadata pruning
and in-memory tests measuring user persistence, with regression coverage. Planner
validation now discards unrequested UI steps before converting their arguments,
preserves dependency references after pruning, and names the failing step in
bounded repair guidance. Required application fields have explicit model guidance. Finder is no longer
misread as a request to find files. Planner and refinement application targets
pass through central entity grounding before any task effects execute. Guessed
bundle identifiers cannot override macOS application-name lookup.

Signed local release qualification and GitHub build/test and secret-scan CI passed.
See [Docs/ReleaseReadiness.md](Docs/ReleaseReadiness.md).

## Earlier local development

The preserved local history records v1.3.1 (UX and latency), v1.3 (assistant
experience), v1.2.x (command surface and file modes), and earlier native automation
work. Those historical tags are not published with the sanitized initial source
snapshot; their messages do not establish verification of v1.3.2.
