# Publication audit — 12 October 2026

## Scope

This pass preserves the existing v1.3.2 working tree and adds release engineering,
documentation and focused fixes. It does not add product capabilities. The last
previous local tag was v1.3.1; the working tree is evaluated independently.

The user selected MIT and authorized a separate sanitized publication repository.
The border-beam 1.4.1 port retains its upstream copyright and full MIT permission
notice in `THIRD_PARTY_NOTICES.md`, verified against the published package.
The original repository, branches, tags and uncommitted development work remain
local. Publication starts from one complete source snapshot, with contributor
metadata that contains no private email. Historical tags are not copied.

## Security and privacy audit

- Gitleaks 8.30.1 scanned all accessible refs and reflogs (19 commits): zero findings.
- The publication source snapshot also passed Gitleaks with values redacted.
- Source, project settings, scripts, image metadata and file inventory were reviewed.
- An old machine-specific HTML report and Xcode user settings were removed from the
  Git index while their local copies were retained. A personal path and private
  commit identity remain only in the preserved original history.
- Build output, databases, recovery data, captures, local secret files, signing
  material and acceptance artifacts are excluded by `.gitignore`.
- Important source, project, icon, asset, test, script and document paths were
  checked against the ignore rules.
- The default development team is empty. Certificate-backed release verification
  uses the developer's explicit `HIRA_SIGNING_TEAM`; CI uses ad-hoc signing.
- Existing public bundle identifiers are retained to preserve app identity and
  macOS permission behavior. No signing certificate, private key or profile is
  included. No secret rotation was indicated by these scans.

This is a repository-readiness audit, not a formal independent security assessment.
Secret scanners have detection limits; continue reviewing contributions and reports.

## Verification

| Gate | Result |
| --- | --- |
| Debug and Release ad-hoc builds | Passed locally |
| Portable regression suite | 334 executed, 23 opt-in/availability skips, zero failures |
| Signed regression suite | 334 executed, 22 opt-in skips, zero failures |
| Focused Undo/storage and planner regression cases | Passed |
| Real native workflows repeated twice | Two iterations, zero failures |
| Genuine window capture test | Passed; four images visually inspected |
| Workflow syntax and shell scripts | actionlint and zsh syntax checks passed |
| Full signed release verifier | Passed: all required gates, zero blockers |
| GitHub build/test and full-history secret scan | [Passed](https://github.com/fateenajaz/hira/actions/runs/38188936447) |

The portable gate intentionally does not infer live TCC/model qualification from
skipped tests. The full signed gate separately opts into real-model and native
permission-dependent checks. Private vulnerability reporting is enabled on GitHub.

The full signed run also passed real-model planning, conversations and follow-ups,
native file/Reminders acceptance, semantic UI and multi-app control, visual
fallback, cancellation, external-effect protection, Release test-code and fixture
exclusion, signing/icon checks, menu-bar typing, latency and baseline comparison.
Maximum sampled idle CPU was 0.0%; user recovery data stayed unchanged and
temporary visual data was empty. All fixture cleanup completed.

## Distribution

This publication supplies source under MIT. It does not supply a notarized installer
or claim App Store approval. The app requires macOS 27; source builds require Xcode
27. The GitHub workflow uses the official `xcode-27` arm64 hosted runner, which is
currently in public preview, and scans full history with a pinned Gitleaks version.
Workflow actions are pinned to commit IDs and have read-only repository permissions.

The application source passed GitHub CI before creating the public v1.3.2 release
tag. Final publication changes retain licensing notices and record this evidence. Build/test
logs and application products remain local or in temporary CI diagnostics, outside
the source tree committed to GitHub.
