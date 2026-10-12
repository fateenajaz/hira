# Release verification

`Scripts/verify-hira-ci.sh` is the portable regression gate. It builds both
configurations with ad-hoc signing and runs the hosted XCTest suite. Live tests
are opt-in and skip unless explicitly enabled. This gate needs no Apple Developer
certificate, Apple Intelligence inference, or user-controlled macOS privacy grant.
It does require the project's macOS 27 / Xcode 27 baseline.

`Scripts/verify-hira-release.sh` is the local release gate. Run it on an eligible
Mac after granting normal macOS permissions, using your own signing team:

```sh
HIRA_SIGNING_TEAM=YOUR_TEAM_ID Scripts/verify-hira-release.sh
```

The script writes `.build/ReleaseVerification/report.txt` and supporting logs,
and stages `DevelopmentProducts/Release/Hira.app`. These are local generated
products and are excluded from Git. Exit zero means every required gate passed;
missing permission or model availability blocks qualification.

The full gate covers:

- Debug and Release builds, signatures, Hardened Runtime and bundle metadata.
- Regression, routing, settings, recovery, storage and activation-policy tests.
- Real Foundation Model planning, conversation, follow-ups and native workflows.
- Accessibility, isolated multi-app sessions, cancellation and visual fallback.
- Release exclusion of DEBUG acceptance code and fixture identifiers.
- Fixture cleanup, untouched user recovery data, temporary observations and idle CPU.
- Menu-bar behavior, summon typing, black-box latency and baseline comparison.

Acceptance uses disposable files under `/tmp/HiraReleaseAcceptance`, dedicated
Reminders data, and a Hira-owned fixture application. It never approves TCC prompts.
The release binary excludes acceptance automation. A local successful run does not
claim notarization, Apple approval, or a formal independent security audit.

See [Docs/ReleaseReadiness.md](Docs/ReleaseReadiness.md) for this publication's
actual results. Historical version tags in the private development repository are
not evidence that the current working tree is qualified.
