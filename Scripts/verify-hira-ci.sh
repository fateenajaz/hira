#!/bin/zsh
# Portable build/regression gate. No developer certificate or privacy grants needed.
set -euo pipefail
project_root="${0:A:h:h}"
cd "$project_root"
derived="$project_root/.build/CI"
mkdir -p "$derived/logs"
args=(-project Hira.xcodeproj -scheme Hira -destination 'platform=macOS'
      -derivedDataPath "$derived" CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual
      DEVELOPMENT_TEAM= CODE_SIGNING_ALLOWED=YES)
xcodebuild -version
for configuration in Debug Release; do
  if ! xcodebuild "${args[@]}" -configuration "$configuration" build > "$derived/logs/build-$configuration.log" 2>&1; then
    tail -80 "$derived/logs/build-$configuration.log"
    exit 1
  fi
done
if ! xcodebuild "${args[@]}" -configuration Debug test > "$derived/logs/tests.log" 2>&1; then
  tail -100 "$derived/logs/tests.log"
  exit 1
fi
# Live, model and capture tests explicitly skip unless opted in; they are local release gates.
if ! /usr/bin/grep -qE 'Executed [1-9][0-9]* tests?, with .*0 failures' "$derived/logs/tests.log"; then
  print -u2 'No successful XCTest execution summary found.'
  exit 1
fi
print 'Debug and Release builds and automated regression tests passed.'
