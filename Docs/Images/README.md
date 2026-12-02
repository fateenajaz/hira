# Application screenshots

These captures show genuine Hira windows with disposable demonstration data.
The capture test submits a bulk move through the command panel in a temporary restricted folder, checks each receipt at its destination, submits Undo and verifies the original files. The provider screenshot shows the local model picker. Preferences and History use isolated test data.

To regenerate on a Mac with Hira's Screen Recording permission:

```sh
TEST_RUNNER_HIRA_DOCUMENTATION_OUTPUT="$PWD/Docs/Images" xcodebuild \
  -project Hira.xcodeproj -scheme Hira -destination 'platform=macOS' \
  -derivedDataPath .build/Documentation DEVELOPMENT_TEAM=YOUR_TEAM_ID \
  -only-testing:HiraTests/DocumentationCaptureTests test
```

Use your own signing team and grant permissions to that build. Inspect every output
before committing it; capture only the Hira window and keep personal data out.
