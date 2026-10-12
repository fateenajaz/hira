# Changelog

## 1.3.2 — release candidate

The previously uncommitted development work adds:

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

This entry becomes a dated release only after the final verification passes.
See [Docs/ReleaseReadiness.md](Docs/ReleaseReadiness.md).

## Earlier local development

The preserved local history records v1.3.1 (UX and latency), v1.3 (assistant
experience), v1.2.x (command surface and file modes), and earlier native automation
work. Those historical tags are not published with the sanitized initial source
snapshot; their messages do not establish verification of v1.3.2.
