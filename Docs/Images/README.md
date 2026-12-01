# Application screenshots

These captures show genuine Hira windows with disposable demonstration data.
The compact chat recalls a synthetic user name. The expanded chat saves a demo project name and asks the local Foundation Model to recall it. The provider screenshot shows the local model picker. The file transaction
uses synthetic notes in a temporary folder. Settings and History use isolated
preferences and in-memory persistence, never the user's conversation history.

To regenerate on a Mac with Hira's Screen Recording permission:

```sh
TEST_RUNNER_HIRA_DOCUMENTATION_OUTPUT="$PWD/Docs/Images" xcodebuild \
  -project Hira.xcodeproj -scheme Hira -destination 'platform=macOS' \
  -derivedDataPath .build/Documentation DEVELOPMENT_TEAM=YOUR_TEAM_ID \
  -only-testing:HiraTests/DocumentationCaptureTests test
```

Use your own signing team and grant permissions to that build. Inspect every output
before committing it; capture only the Hira window and keep personal data out.
