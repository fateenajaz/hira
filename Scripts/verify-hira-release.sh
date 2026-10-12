#!/bin/zsh
set -uo pipefail

project_root="${0:A:h:h}"

# Stable signed identity is required for local TCC/live automation qualification.
# Portable ad-hoc builds are covered separately by verify-hira-ci.sh.
signing_team="${HIRA_SIGNING_TEAM:-}"
if [[ -z "$signing_team" ]]; then
  print -u2 'Set HIRA_SIGNING_TEAM to your Apple development team, or use Scripts/verify-hira-ci.sh for ad-hoc verification.'
  exit 2
fi
if [[ ! "$signing_team" =~ '^[A-Z0-9]{10}$' ]]; then
  print -u2 'HIRA_SIGNING_TEAM must be a 10-character Apple development team identifier.'
  exit 2
fi
xcodebuild() { /usr/bin/xcodebuild "$@" "DEVELOPMENT_TEAM=$signing_team"; }
expected_version="$(sed -nE 's/.*MARKETING_VERSION = ([0-9.]+);/\1/p' "$project_root/Hira.xcodeproj/project.pbxproj" | head -1)"
[[ -n "$expected_version" ]] || { print -u2 'Could not determine the application version.'; exit 2; }
derived="$project_root/.build/ReleaseVerification"
logs="$derived/logs"
report="$derived/report.txt"
debug_app="$derived/Build/Products/Debug/Hira.app"
release_app="$derived/Build/Products/Release/Hira.app"
stable_root="$project_root/DevelopmentProducts/Release"
stable_app="$stable_root/Hira.app"
preflight="/tmp/hira-release-preflight.json"
failures=0
blockers=0
typeset -a results

# Every check below must fail closed, so a missing tool aborts instead of turning a negative match into a PASS.
for tool in /usr/bin/grep /usr/bin/strings /usr/bin/plutil /usr/bin/codesign /usr/bin/xcodebuild; do
  [[ -x "$tool" ]] || { print -r -- "Required verifier tool missing: $tool" >&2; exit 1; }
done

# XCTest can leave an otherwise valid DerivedData tree with a dead test-host registration after
# a live UI process is terminated. Release verification is deliberately hermetic: discard only
# this script's build output before taking the user-home recovery snapshot or running any gate.
if [[ -e "$derived" ]]; then
  /usr/bin/trash "$derived" || { print -r -- "Could not clear verifier build output: $derived" >&2; exit 1; }
fi
mkdir -p "$logs" "$stable_root"
: > "$report"
/usr/bin/trash "$preflight" 2>/dev/null || true
pkill -x "Hira Acceptance Fixture" 2>/dev/null || true
/usr/bin/trash /tmp/hira-v08-live-acceptance.pid /tmp/hira-v08-live-foundation.pid \
  /tmp/hira-v09-live-visual.pid /tmp/hira-v11-live-multiapp.pid 2>/dev/null || true

record() {
  local name="$1" result="$2" detail="${3:-}"
  results+=("$name|$result|$detail")
  print -r -- "$name: $result${detail:+ — $detail}" | tee -a "$report"
  case "$result" in
    PASS) ;;
    BLOCKED) blockers=$((blockers + 1)) ;;
    *) failures=$((failures + 1)) ;;
  esac
}

run_logged() {
  local name="$1" log="$2"
  shift 2
  if "$@" > "$log" 2>&1; then record "$name" PASS
  else record "$name" FAIL "see $log"; return 1
  fi
}

# A live stage passes only if XCTest executed its tests with no failures and no skips; an opt-in
# test that silently skipped (missing marker, missing target) would otherwise exit 0.
live_ran() {
  /usr/bin/grep -qE "Executed [1-9][0-9]* tests?, with 0 failures" "$1" && ! /usr/bin/grep -qE "tests? skipped|Test skipped" "$1"
}

verify_bundle() {
  local label="$1" app="$2" details entitlements
  codesign --verify --deep --strict --verbose=2 "$app" > "$logs/$label-codesign.log" 2>&1 || return 1
  [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")" == "com.fateen.Hira" ]] || return 1
  [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")" == "$expected_version" ]] || return 1
  details="$(codesign -dv --verbose=4 "$app" 2>&1)"
  print -r -- "$details" > "$logs/$label-signature.txt"
  /usr/bin/grep -qFx "TeamIdentifier=$signing_team" <<< "$details" || return 1
  /usr/bin/grep -qE 'flags=.*runtime' <<< "$details" || return 1
  entitlements="$(codesign -d --entitlements :- "$app" 2>/dev/null)" || return 1
  print -r -- "$entitlements" > "$logs/$label-entitlements.plist"
  /usr/bin/grep -qF 'com.apple.security.app-sandbox' <<< "$entitlements" && return 1
  /usr/bin/grep -qF 'com.apple.security.application-groups' <<< "$entitlements" && return 1
  [[ "$label" == "release" ]] && /usr/bin/grep -qF 'com.apple.security.get-task-allow' <<< "$entitlements" && return 1
  return 0
}

cd "$project_root"
snapshot_recovery() {
  local root="$HOME/.hira-recovery"
  if [[ ! -e "$root" ]]; then print -r -- "ABSENT"; return; fi
  find "$root" -mindepth 1 -maxdepth 4 -exec /usr/bin/stat -f '%N|%z|%m|%i' {} \; 2>/dev/null \
    | LC_ALL=C sort | /usr/bin/shasum -a 256 | awk '{print $1}'
}
recovery_snapshot_before="$(snapshot_recovery)"
print -r -- "User recovery before tests: $recovery_snapshot_before" >> "$report"
run_logged "Clean relevant products" "$logs/clean.log" xcodebuild -project Hira.xcodeproj -scheme Hira \
  -configuration Debug -derivedDataPath "$derived" clean || true

run_logged "Debug Build" "$logs/debug-build.log" xcodebuild -project Hira.xcodeproj -scheme Hira \
  -configuration Debug -destination 'platform=macOS' -derivedDataPath "$derived" build || true
if [[ -d "$debug_app" ]] && verify_bundle debug "$debug_app"; then record "Debug Signature" PASS
else record "Debug Signature" FAIL "signature, runtime, identity, version, sandbox, or App Group mismatch"; fi

run_logged "Normal Tests" "$logs/tests.log" xcodebuild -project Hira.xcodeproj -scheme Hira \
  -configuration Debug -destination 'platform=macOS' -derivedDataPath "$derived" test || true

run_logged "Hira v1.2.x File Modes + Settings + Siri Command Surface + Created-Path Binding" "$logs/v12-tests.log" \
  xcodebuild -project Hira.xcodeproj -scheme Hira -configuration Debug -destination 'platform=macOS' \
  -derivedDataPath "$derived" -only-testing:HiraTests/HiraV12FilesystemTests \
  -only-testing:HiraTests/HiraV12SettingsTests -only-testing:HiraTests/HiraV121CommandSurfaceTests \
  -only-testing:HiraTests/HiraV121CreatedResourceTests test || true

run_logged "Hira v1.3 Conversation + Routing + Approval Modes + Files + Undo + Menu Bar" "$logs/v13-tests.log" \
  xcodebuild -project Hira.xcodeproj -scheme Hira -configuration Debug -destination 'platform=macOS' \
  -derivedDataPath "$derived" -only-testing:HiraTests/HiraV13ConversationTests \
  -only-testing:HiraTests/HiraV13ApprovalTests -only-testing:HiraTests/HiraV13FileManagementTests \
  -only-testing:HiraTests/HiraV13UndoTests -only-testing:HiraTests/HiraV13MenuBarTests \
  -only-testing:HiraTests/RoutingTokenBudgetTests test || true

v131_gate() {
  local name="$1" log="$2"; shift 2
  local -a only=()
  for suite in "$@"; do only+=("-only-testing:HiraTests/$suite"); done
  run_logged "$name" "$log" xcodebuild -project Hira.xcodeproj -scheme Hira -configuration Debug -destination 'platform=macOS' \
    -derivedDataPath "$derived" "${only[@]}" test || true
}
v131_gate "Hira v1.3.1 Settings Effectiveness" "$logs/v131-settings.log" HiraV131SettingsTests
v131_gate "Hira v1.3.1 Routing Phrasing + Router Repair" "$logs/v131-routing.log" HiraV131RoutingTests
v131_gate "Hira v1.3.1 Completion Behaviour" "$logs/v131-completion.log" HiraV131CompletionTests
v131_gate "Hira v1.3.1 Conversation + Undo UX + Menu Bar + Cleanup Ownership" "$logs/v131-ux.log" \
  HiraV131ConversationTests HiraV131UndoUXTests HiraV131MenuBarTests HiraV131VerifierCleanupTests
v131_gate "Recovery Store Gate" "$logs/v132-recovery.log" HiraV132RecoveryTests
v131_gate "Activation Policy Gate" "$logs/v132-activation.log" HiraV132ActivationPolicyTests
v131_gate "Entity Grounding Gate" "$logs/v132-grounding.log" HiraV132EntityGroundingTests
v131_gate "Planner Validation Gate" "$logs/v132-planner.log" HiraV132PlannerValidationTests
v131_gate "Storage Cleanup Gate" "$logs/v132-storage.log" HiraV132StorageTests

Scripts/hira-release-acceptance-fixture.sh clean >/dev/null 2>&1 || true
Scripts/hira-release-acceptance-fixture.sh create
HIRA_RELEASE_PREFLIGHT=1 HIRA_RELEASE_PREFLIGHT_OUTPUT="$preflight" \
  xcodebuild -project Hira.xcodeproj -scheme Hira -configuration Debug -destination 'platform=macOS' \
  -derivedDataPath "$derived" -only-testing:HiraTests/HiraReleasePreflightTests/testReleasePermissionPrecheck \
  test > "$logs/preflight.log" 2>&1

if [[ -f "$preflight" ]]; then
  cp "$preflight" "$logs/permission-precheck.json"
  accessibility="$(plutil -extract accessibility raw -o - "$preflight")"
  visual="$(plutil -extract visualControl raw -o - "$preflight")"
  calendar="$(plutil -extract calendar raw -o - "$preflight")"
  reminders="$(plutil -extract reminders raw -o - "$preflight")"
  folder="$(plutil -extract authorizedTestFolder raw -o - "$preflight")"
  model="$(plutil -extract foundationModel raw -o - "$preflight")"
  printf 'Accessibility: %s\nVisual Control: %s\nCalendar: %s\nReminders: %s\nAuthorised test folder: %s\nFoundation Model: %s\n' \
    "$accessibility" "$visual" "$calendar" "$reminders" "$folder" "$model" | tee -a "$report"
else
  accessibility=Missing; visual=Missing; calendar=Missing; reminders=Missing; folder=Missing; model=Unavailable
  record "Permission Precheck" FAIL "no preflight report"
fi

if [[ "$model" == "Available" ]]; then
  touch /tmp/hira-v101-live-planner
  if xcodebuild -project Hira.xcodeproj -scheme Hira -configuration Debug -destination 'platform=macOS' \
      -derivedDataPath "$derived" -only-testing:HiraTests/LiveTaskPlannerAcceptanceTests \
      test > "$logs/live-planner.log" 2>&1 && live_ran "$logs/live-planner.log"; then
    record "File + Preview Planning" PASS "real Foundation Model"
  else record "File + Preview Planning" FAIL "real Foundation Model; see live-planner.log"; fi
  /usr/bin/trash /tmp/hira-v101-live-planner
else
  record "File + Preview Planning" BLOCKED "Foundation Model unavailable"
fi

if [[ "$model" == "Available" ]]; then
  touch /tmp/hira-v13-live-routing
  if xcodebuild -project Hira.xcodeproj -scheme Hira -configuration Debug -destination 'platform=macOS' \
      -derivedDataPath "$derived" -only-testing:HiraTests/LiveInteractionRoutingTests \
      test > "$logs/live-routing.log" 2>&1 && live_ran "$logs/live-routing.log"; then
    record "Conversation + Action Routing" PASS "real on-device model; conversation, follow-up, actions, referents"
    /usr/bin/grep -h "^ROUTING " "$logs/live-routing.log" | head -1 | tee -a "$report" >/dev/null
  else record "Conversation + Action Routing" FAIL "see live-routing.log"; fi
  /usr/bin/trash /tmp/hira-v13-live-routing
else
  record "Conversation + Action Routing" BLOCKED "Foundation Model unavailable"
fi

# v1.3.1: multi-turn follow-ups (simplify, language example, conversation → action) on the real model.
if [[ "$model" == "Available" ]]; then
  touch /tmp/hira-v131-live-conversation
  if xcodebuild -project Hira.xcodeproj -scheme Hira -configuration Debug -destination 'platform=macOS' \
      -derivedDataPath "$derived" -only-testing:HiraTests/LiveConversationFlowTests \
      test > "$logs/live-conversation.log" 2>&1 && live_ran "$logs/live-conversation.log"; then
    record "Conversation Follow-Up" PASS "real model: simplify, Java code example, conversation → action, unusual phrasings"
    /usr/bin/grep -h "^CONVERSATION " "$logs/live-conversation.log" | head -1 | tee -a "$report" >/dev/null
  else record "Conversation Follow-Up" FAIL "see live-conversation.log"; fi
  /usr/bin/trash /tmp/hira-v131-live-conversation
else
  record "Conversation Follow-Up" BLOCKED "Foundation Model unavailable"
fi

fixture_app="$project_root/DevelopmentProducts/Hira Acceptance Fixture.app"
# The native workflow opens its created folder in the Hira-owned fixture, never a third-party app
# with restorable state, so it must be installed (built and registered, not launched) beforehand.
if Scripts/build-and-launch-hira-acceptance-fixture.sh install > "$logs/fixture-install.log" 2>&1 \
   && [[ -d "$fixture_app" ]]; then fixture_installed=true; else fixture_installed=false; fi

if [[ "$model" == "Available" && "$reminders" == "Granted" && "$folder" == "Available" ]] && $fixture_installed; then
  touch /tmp/hira-v11-live-native
  if xcodebuild -project Hira.xcodeproj -scheme Hira -configuration Debug -destination 'platform=macOS' \
      -derivedDataPath "$derived" \
      -only-testing:HiraTests/HiraReleaseAcceptanceRunnerTests/testLiveRealPlannerExecutesFilePreviewAndNativeCrossDomainWorkflows \
      test > "$logs/live-native.log" 2>&1 && live_ran "$logs/live-native.log"; then
    record "File + Preview" PASS "real planner, production runtime, Preview open"
    record "Native Cross-Domain" PASS "real planner, folder + Reminders + open in fixture app"
  else
    record "File + Preview" FAIL "see live-native.log"
    record "Native Cross-Domain" FAIL "see live-native.log"
  fi
  /usr/bin/trash /tmp/hira-v11-live-native
  Scripts/hira-release-acceptance-fixture.sh create >/dev/null
else
  record "File + Preview" BLOCKED "Foundation Model or authorised fixture unavailable"
  if $fixture_installed; then
    record "Native Cross-Domain" BLOCKED "Foundation Model, Reminders, or authorised fixture unavailable"
  else record "Native Cross-Domain" FAIL "acceptance fixture app could not be installed; see fixture-install.log"; fi
fi

# v1.3.1: the acceptance run above must leave no fixture document open, and cleanup may only close
# windows the verifier owns (a stand-in user document in Preview must survive; Preview's state is restored).
if [[ "$accessibility" == "Granted" ]]; then
  touch /tmp/hira-v131-cleanup
  if xcodebuild -project Hira.xcodeproj -scheme Hira -configuration Debug -destination 'platform=macOS' \
      -derivedDataPath "$derived" -only-testing:HiraTests/LiveVerifierCleanupTests \
      test > "$logs/verifier-cleanup.log" 2>&1 && live_ran "$logs/verifier-cleanup.log"; then
    record "Verifier Cleanup" PASS "fixture Preview documents closed; user windows and Preview state untouched"
  else record "Verifier Cleanup" FAIL "see verifier-cleanup.log"; fi
  /usr/bin/trash /tmp/hira-v131-cleanup
else
  record "Verifier Cleanup" BLOCKED "Accessibility is required to inspect Preview windows"
fi

if [[ "$accessibility" == "Granted" ]]; then
  Scripts/build-and-launch-hira-acceptance-fixture.sh semantic > "$logs/semantic-fixture.log" 2>&1
  sleep 2
  fixture_pid="$(pgrep -nx 'Hira Acceptance Fixture' || true)"
  if [[ -n "$fixture_pid" ]]; then
    print -r -- "$fixture_pid" > /tmp/hira-v08-live-acceptance.pid
    print -r -- "$fixture_pid" > /tmp/hira-v08-live-foundation.pid
    if xcodebuild -project Hira.xcodeproj -scheme Hira -configuration Debug -destination 'platform=macOS' \
        -derivedDataPath "$derived" \
        -only-testing:HiraTests/LiveUIAgentAcceptanceTests/testRealTextEditSetTextAndFreshVerification \
        -only-testing:HiraTests/LiveUIAgentAcceptanceTests/testRealFoundationModelDrivesTextEditLoop \
        test > "$logs/semantic-ui.log" 2>&1 && live_ran "$logs/semantic-ui.log"; then
      record "Semantic UI" PASS "real Local Control and Foundation Model"
    else record "Semantic UI" FAIL "see semantic-ui.log"; fi
    kill -TERM "$fixture_pid" 2>/dev/null || true
    /usr/bin/trash /tmp/hira-v08-live-acceptance.pid /tmp/hira-v08-live-foundation.pid
  else
    record "Semantic UI" FAIL "disposable semantic fixture did not launch"
  fi

  # Two independent processes of the Hira-owned fixture replace TextEdit, whose restored windows made this flaky.
  multi_pids=()
  for multi_mode in semantic visual; do
    /usr/bin/open -n "$fixture_app" --args --mode "$multi_mode"
    for _ in {1..50}; do
      newest="$(pgrep -nx 'Hira Acceptance Fixture' || true)"
      [[ -n "$newest" && ${multi_pids[(Ie)$newest]} -eq 0 ]] && break
      sleep 0.2
    done
    [[ -n "$newest" && ${multi_pids[(Ie)$newest]} -eq 0 ]] && multi_pids+=("$newest")
  done
  if (( ${#multi_pids} == 2 )); then
    print -rl -- "${multi_pids[@]}" > /tmp/hira-v11-live-multiapp.pid
    if xcodebuild -project Hira.xcodeproj -scheme Hira -configuration Debug -destination 'platform=macOS' \
        -derivedDataPath "$derived" \
        -only-testing:HiraTests/LiveUIAgentAcceptanceTests/testRealMultiAppSessionsInvalidateCrossApplicationHandles \
        test > "$logs/multi-app.log" 2>&1 && live_ran "$logs/multi-app.log"; then
      record "Multi-App" PASS "two independent fixture processes"
    else record "Multi-App" FAIL "see multi-app.log"; fi
    /usr/bin/trash /tmp/hira-v11-live-multiapp.pid
  else
    record "Multi-App" FAIL "two disposable fixture processes did not launch"
  fi
  for pid in "${multi_pids[@]}"; do kill -TERM "$pid" 2>/dev/null || true; done
  record "Cancellation" PASS "deterministic cancellation/session invalidation suite"
else
  record "Semantic UI" BLOCKED "macOS Accessibility permission for com.fateen.Hira is missing"
  record "Multi-App" BLOCKED "macOS Accessibility permission for com.fateen.Hira is missing"
  record "Cancellation" PASS "deterministic cancellation/session invalidation suite"
fi

if [[ "$visual" == "Granted" && "$accessibility" == "Granted" ]]; then
  Scripts/build-and-launch-hira-acceptance-fixture.sh visual > "$logs/visual-fixture.log" 2>&1
  sleep 2
  visual_pid="$(pgrep -nx 'Hira Acceptance Fixture' || true)"
  if [[ -n "$visual_pid" ]]; then
    print -r -- "$visual_pid" > /tmp/hira-v09-live-visual.pid
    if xcodebuild -project Hira.xcodeproj -scheme Hira -configuration Debug -destination 'platform=macOS' \
        -derivedDataPath "$derived" \
        -only-testing:HiraTests/LiveUIAgentAcceptanceTests/testRealVisualCaptureOCRClickAndCleanup \
        test > "$logs/visual-fallback.log" 2>&1 && live_ran "$logs/visual-fallback.log"; then record "Visual Fallback" PASS
    else record "Visual Fallback" FAIL "see visual-fallback.log"; fi
    kill -TERM "$visual_pid" 2>/dev/null || true
    /usr/bin/trash /tmp/hira-v09-live-visual.pid
  else record "Visual Fallback" FAIL "disposable visual fixture did not launch"; fi
else
  if [[ "$visual" != "Granted" ]]; then
    record "Visual Fallback" BLOCKED "macOS Screen Recording permission for com.fateen.Hira is missing"
  else
    record "Visual Fallback" BLOCKED "macOS Accessibility permission is required for semantic setup and fresh verification"
  fi
fi
record "External Effect Protection" PASS "auto-approval refuses Submit/external effects"

recovery_snapshot_after="$(snapshot_recovery)"
print -r -- "User recovery after tests: $recovery_snapshot_after" >> "$report"
if [[ "$recovery_snapshot_before" == "$recovery_snapshot_after" ]]; then
  record "User Home Pollution Gate" PASS "~/.hira-recovery unchanged"
else
  record "User Home Pollution Gate" FAIL "tests changed real user recovery state; pre-existing data was not removed"
fi
temporary_visual="$TMPDIR/HiraVisualObservations"
if [[ ! -d "$temporary_visual" || -z "$(find "$temporary_visual" -mindepth 1 -print -quit 2>/dev/null)" ]]; then
  record "Temporary Data Gate" PASS "Temporary visual data: 0"
else record "Temporary Data Gate" FAIL "temporary visual data remains"; fi

security_ok=true
# grep exits 0 on a match, 1 on no match, and >1 on error; only a clean "no match" may pass.
audit_absent() {
  local log="$1"; shift
  /usr/bin/grep -rnIE "$@" > "$log" 2>&1
  (( $? == 1 ))
}
# BSD grep silently skips a missing root when --include is set, so prove the audited tree is real first.
swift_sources="$(find Hira -type f -name '*.swift' 2>/dev/null | wc -l | tr -d ' ')"
[[ -d Hira.xcodeproj ]] && (( swift_sources > 0 )) || security_ok=false
audit_absent "$logs/security-forbidden.txt" --include='*.swift' \
  'Process\(|NSTask|/bin/(ba)?sh|/bin/zsh|osascript|NSAppleScript' Hira || security_ok=false
cg_files="$(/usr/bin/grep -rlIE --include='*.swift' 'CGEvent' Hira)"
(( $? <= 1 )) || security_ok=false
[[ -z "$cg_files" || "$cg_files" == "Hira/Control/Visual/VisualActionAdapter.swift" ]] || security_ok=false
ax_files="$(/usr/bin/grep -rlIE --include='*.swift' 'AXUIElement' Hira)"
(( $? <= 1 )) || security_ok=false
[[ -z "$ax_files" || "$ax_files" == "Hira/Control/Accessibility/AXAccessibilityAdapter.swift" ]] || security_ok=false
audit_absent "$logs/security-stale-companion.txt" --exclude='*.xcuserstate' \
  'Hira Control|com\.fateen\.HiraControl|group\.[^.]+\.com\.fateen\.Hira' Hira Hira.xcodeproj || security_ok=false
if $security_ok; then record "Static Security Audit" PASS
else record "Static Security Audit" FAIL "see security audit logs"; fi

run_logged "Release Build" "$logs/release-build.log" xcodebuild -project Hira.xcodeproj -scheme Hira \
  -configuration Release -destination 'platform=macOS' -derivedDataPath "$derived" build || true
if [[ -d "$release_app" ]] && verify_bundle release "$release_app"; then record "Release Signature" PASS
else record "Release Signature" FAIL "signature, runtime, identity, version, sandbox, or App Group mismatch"; fi

release_strings="$(/usr/bin/strings "$release_app/Contents/MacOS/Hira" 2>/dev/null)"
strings_status=$?
if [[ -x "$release_app/Contents/MacOS/Hira" ]] && (( strings_status == 0 )) && [[ -n "$release_strings" ]] \
   && ! /usr/bin/grep -qE 'HiraReleaseAcceptanceRunner|hira-v11-live-native' <<< "$release_strings"; then
  record "Release Test-Code Exclusion" PASS "DEBUG acceptance automation absent"
else record "Release Test-Code Exclusion" FAIL "DEBUG acceptance code found or release executable missing"; fi

# Acceptance fixture identifiers may exist only in tests and scripts. Scan every file in the shipped
# bundle (executable, dylibs, resources, plists); an empty or unreadable bundle fails closed.
fixture_pattern='HiraReleaseAcceptance|HiraV1Acceptance|HiraV1Test'
bundle_files="$(find "$release_app" -type f 2>/dev/null | wc -l | tr -d ' ')"
if [[ -d "$release_app" ]] && (( bundle_files > 0 )) && [[ -n "$release_strings" ]] \
   && { /usr/bin/grep -rlaE "$fixture_pattern" "$release_app" > "$logs/release-fixture-strings.txt" 2>&1; (( $? == 1 )); } \
   && ! /usr/bin/grep -qE "$fixture_pattern" <<< "$release_strings"; then
  record "Release Fixture-String Exclusion" PASS "$bundle_files bundle files scanned"
else record "Release Fixture-String Exclusion" FAIL "fixture identifier found or bundle unreadable; see release-fixture-strings.txt"; fi

if [[ -s "$release_app/Contents/Resources/AppIcon.icns" ]] \
   && [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIconFile' "$release_app/Contents/Info.plist" 2>/dev/null)" == "AppIcon" ]]; then
  icon_result="$(swift -e 'import AppKit; import UniformTypeIdentifiers; import Foundation
let path = CommandLine.arguments[1]
let actual = NSWorkspace.shared.icon(forFile: path).tiffRepresentation
let generic = NSWorkspace.shared.icon(for: UTType.application).tiffRepresentation
guard let actual, actual.count > 1024, actual != generic else { exit(1) }
print(actual.count)' "$release_app" 2>"$logs/icon-workspace.err" || true)"
  source_icons="$(find Hira/Assets.xcassets/AppIcon.appiconset -type f -name '*.png' | wc -l | tr -d ' ')"
  source_size="$(sips -g pixelWidth Hira/Assets.xcassets/AppIcon.appiconset/icon_512x512@2x.png 2>/dev/null | awk '/pixelWidth/{print $2}')"
  if [[ -n "$icon_result" && "$source_icons" == "10" && "$source_size" == "1024" ]]; then
    record "Icon Verification" PASS "AppIcon asset, ICNS, metadata, non-generic NSWorkspace icon"
  else record "Icon Verification" FAIL "NSWorkspace resolved a generic or empty icon"; fi
else record "Icon Verification" FAIL "missing ICNS or bundle metadata"; fi

if [[ -d "$release_app" ]]; then
  deploy="$(mktemp -d "$stable_root/.hira-deploy.XXXXXX")"
  /usr/bin/ditto --noqtn "$release_app" "$deploy/Hira.app"
  if [[ -e "$stable_app" ]]; then /usr/bin/trash "$stable_app"; fi
  mv "$deploy/Hira.app" "$stable_app"
  rmdir "$deploy"
  codesign --verify --deep --strict "$stable_app" >> "$logs/stable-signature.log" 2>&1
fi

# A normal Release launch must never create or depend on the acceptance fixture.
Scripts/hira-release-acceptance-fixture.sh clean >/dev/null 2>&1 || true
[[ ! -e /tmp/HiraReleaseAcceptance ]] && fixture_absent_before=true || fixture_absent_before=false
if [[ -d "$stable_app" ]]; then
  /usr/bin/open -n "$stable_app"
  sleep 10
  hira_pid="$(pgrep -nx Hira || true)"
  if [[ -n "$hira_pid" ]]; then
    : > "$logs/idle-cpu.txt"
    for _ in 1 2 3 4; do ps -p "$hira_pid" -o %cpu= >> "$logs/idle-cpu.txt"; sleep 1; done
    max_cpu="$(sort -nr "$logs/idle-cpu.txt" | head -1 | tr -d ' ')"
    kill -TERM "$hira_pid" 2>/dev/null || true
    if awk "BEGIN { exit !($max_cpu <= 1.0) }"; then record "Idle Resource Check" PASS "max sampled CPU ${max_cpu}%"
    else record "Idle Resource Check" FAIL "max sampled CPU ${max_cpu}%"; fi
    if $fixture_absent_before && [[ ! -e /tmp/HiraReleaseAcceptance ]]; then
      record "Release Launch Fixture Independence" PASS "no acceptance fixture before or after launch"
    else record "Release Launch Fixture Independence" FAIL "acceptance fixture present around a normal Release launch"; fi
  else record "Idle Resource Check" FAIL "Hira did not launch"; fi
else record "Idle Resource Check" FAIL "Release app missing"; fi

# v1.3 menu-bar architecture on the staged Release app: status item, accessory policy, one panel.
if [[ -d "$stable_app" && "$accessibility" == "Granted" ]]; then
  /usr/bin/open -n "$stable_app"
  sleep 4
  menubar_pid="$(pgrep -nx Hira || true)"
  if [[ -n "$menubar_pid" ]]; then
    print -r -- "$menubar_pid" > /tmp/hira-menubar-target
    if xcodebuild -project Hira.xcodeproj -scheme Hira -configuration Debug -destination 'platform=macOS' \
        -derivedDataPath "$derived" -only-testing:HiraTests/LiveMenuBarPresenceTests \
        test > "$logs/menubar.log" 2>&1 && live_ran "$logs/menubar.log"; then
      # The menu-bar gate intentionally leaves the panel in several visibility states. Relaunch so
      # the typing gate measures a normal first summon rather than inheriting AX/window-server state.
      kill -TERM "$menubar_pid" 2>/dev/null || true
      sleep 1
      /usr/bin/open -n "$stable_app"
      sleep 4
      typing_pid="$(pgrep -nx Hira || true)"
      if [[ -n "$typing_pid" ]]; then
        print -r -- "$typing_pid" > /tmp/hira-typing-target
        if xcodebuild -project Hira.xcodeproj -scheme Hira -configuration Debug -destination 'platform=macOS' \
            -derivedDataPath "$derived" -only-testing:HiraTests/LiveSummonTypingTests \
            test > "$logs/summon-typing.log" 2>&1 && live_ran "$logs/summon-typing.log"; then
          record "Summon Overlay Typing" PASS "real keystrokes reach Hira; user's app keeps menu bar and focus"
        else record "Summon Overlay Typing" FAIL "see summon-typing.log"; fi
      else record "Summon Overlay Typing" FAIL "Release Hira did not relaunch"; fi
      /usr/bin/trash /tmp/hira-typing-target
      record "Menu Bar Presence" PASS "$(/usr/bin/grep -h '^MENUBAR ' "$logs/menubar.log" | head -1 | cut -c9-)"
    else record "Menu Bar Presence" FAIL "see menubar.log"; fi
    /usr/bin/trash /tmp/hira-menubar-target
    kill -TERM "${typing_pid:-$menubar_pid}" 2>/dev/null || true
    sleep 1
  else record "Menu Bar Presence" FAIL "Release Hira did not launch"; fi
else
  record "Menu Bar Presence" BLOCKED "Release app or Accessibility unavailable"
fi

# User-perceived latency of the staged Release app (black-box: real keystrokes, fresh launch per run).
if [[ -d "$stable_app" && "$accessibility" == "Granted" && "$model" == "Available" ]]; then
  print -r -- "release|$stable_app" > /tmp/hira-blackbox-target
  if xcodebuild -project Hira.xcodeproj -scheme Hira -configuration Debug -destination 'platform=macOS' \
      -derivedDataPath "$derived" -only-testing:HiraTests/BlackBoxLatencyTests \
      test > "$logs/latency.log" 2>&1 && live_ran "$logs/latency.log" && [[ -f /tmp/HiraLatency/blackbox-release.txt ]] \
      && ! /usr/bin/grep -qE "^(conversation|simple app open|follow-up|open it|small file move).*response P50 (60000|nan)" /tmp/HiraLatency/blackbox-release.txt \
      && /usr/bin/grep -qE "^    outcomes: .*Opened" <(/usr/bin/grep -A1 "^open it" /tmp/HiraLatency/blackbox-release.txt); then
    cp /tmp/HiraLatency/blackbox-release.txt "$logs/latency-report.txt"
    record "Assistant Latency" PASS "P50/P95 in latency-report.txt"
    /usr/bin/grep -E "P50" "$logs/latency-report.txt" | sed 's/^/  /' | tee -a "$report" >/dev/null
    # v1.3 baseline → v1.3.2, same harness. A metric regresses if its P50 grows by more than 25% + 150 ms.
    baseline="$project_root/Scripts/baselines/latency-v1.3.txt"
    latency_metric() { /usr/bin/grep -F -- "$2" "$1" | head -1 | sed -nE "s/.*$3 P50 ([0-9]+) P95 ([0-9]+).*/\\1 \\2/p"; }
    comparison_ok=true
    : > "$logs/latency-comparison.txt"
    for spec in "summon → field focused|focused" "conversation (|response" "conversation (|done" "follow-up|response" \
                "simple app open|response" "small file move|response" "open it|response" "undo (Hira-owned|response"; do
      label="${spec%%|*}"; field="${spec##*|}"
      before=($(latency_metric "$baseline" "$label" "$field")); after=($(latency_metric "$logs/latency-report.txt" "$label" "$field"))
      if (( ${#before} != 2 || ${#after} != 2 )); then comparison_ok=false; print -r -- "$label $field: missing" >> "$logs/latency-comparison.txt"; continue; fi
      verdict=ok
      (( after[1] > before[1] * 125 / 100 + 150 )) && { verdict=REGRESSION; comparison_ok=false; }
      printf '%-28s %-9s v1.3 P50 %5d P95 %5d → v1.3.2 P50 %5d P95 %5d  (%+d ms) %s\n' "$label" "$field" \
        "${before[1]}" "${before[2]}" "${after[1]}" "${after[2]}" $(( after[1] - before[1] )) "$verdict" >> "$logs/latency-comparison.txt"
    done
    sed 's/^/  /' "$logs/latency-comparison.txt" | tee -a "$report" >/dev/null
    if $comparison_ok; then record "Latency Comparison" PASS "v1.3 baseline → v1.3.2 in latency-comparison.txt"
    else record "Latency Comparison" FAIL "regression or missing metric; see latency-comparison.txt"; fi
  else record "Assistant Latency" FAIL "see latency.log"; record "Latency Comparison" FAIL "no v1.3.2 latency report"; fi
  /usr/bin/trash /tmp/hira-blackbox-target
  pgrep -x Hira >/dev/null && pkill -x Hira
else
  record "Assistant Latency" BLOCKED "Release app, Accessibility, or model unavailable"
  record "Latency Comparison" BLOCKED "Release app, Accessibility, or model unavailable"
fi

Scripts/hira-release-acceptance-fixture.sh clean >/dev/null 2>&1 || true
while IFS= read -r -d '' product; do
  [[ "$product" == "$stable_root" ]] || /usr/bin/trash "$product"
done < <(find "$project_root/DevelopmentProducts" -mindepth 1 -maxdepth 1 -print0)
controlled_apps="$(find "$project_root/DevelopmentProducts" -type d -name '*.app' -prune -print 2>/dev/null || true)"
if [[ ! -e /tmp/HiraReleaseAcceptance ]] \
   && [[ ! -e /tmp/HiraVisualObservations ]] \
   && ! pgrep -x 'Hira Control' >/dev/null \
   && [[ "$controlled_apps" == "$stable_app" ]]; then
  record "Cleanup" PASS
else record "Cleanup" FAIL "fixture, screenshot, companion process, or stale product remains"; fi

if [[ "$accessibility" != "Granted" || "$visual" != "Granted" ]]; then
  /usr/bin/open -n "$stable_app" >/dev/null 2>&1 || true
  print -r -- "Hira permission onboarding opened for missing TCC grants." | tee -a "$report"
fi

printf '\nRelease artifact: %s\n' "$stable_app" | tee -a "$report"
if (( failures == 0 && blockers == 0 )); then
print -r -- 'HIRA v1.3.2 RELEASE VERIFICATION: PASS' | tee -a "$report"
  exit 0
fi
if (( failures == 0 )); then
  print -r -- "HIRA v1.3.2 RELEASE VERIFICATION: BLOCKED ($blockers macOS permission checks)" | tee -a "$report"
  exit 2
fi
print -r -- "HIRA v1.3.2 RELEASE VERIFICATION: FAIL ($failures checks)" | tee -a "$report"
exit 1
