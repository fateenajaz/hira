# Contributing

Use Xcode 27 and macOS 27 on Apple silicon. Open `Hira.xcodeproj` and use the
shared `Hira` scheme. There are no external Swift package dependencies.

Before submitting a change:

1. Keep capabilities typed and enforce authorization in the runtime, not prompts.
2. Use disposable fixtures and isolated persistence/recovery stores in tests.
3. Run `Scripts/verify-hira-ci.sh` for builds and automated regression tests.
4. For automation or permissions changes, also run `Scripts/verify-hira-release.sh`
   on an eligible Mac with the normal user-granted permissions.
5. Describe behavior, verification, and any limitations in the pull request.

Never commit local databases, logs, signing credentials, screenshots of personal
content, or build products. New UI documentation should use genuine app captures
with synthetic data. Changes to Undo must preserve newer user data and diagnose
uncertain recovery instead of deleting it.

Contributions are provided under the repository's [MIT license](../LICENSE).
