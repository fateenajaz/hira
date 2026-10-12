#!/bin/zsh
set -euo pipefail

project_root="${0:A:h:h}"
products_dir="$project_root/DevelopmentProducts"
derived_data_dir="$products_dir/AcceptanceFixtureDerivedData"
built_app="$derived_data_dir/Build/Products/Debug/Hira Acceptance Fixture.app"
stable_app="$products_dir/Hira Acceptance Fixture.app"
mode="${1:-semantic}"

case "$mode" in
  semantic|visual|external|cancellation|install) ;;
  *) echo "Usage: $0 [semantic|visual|external|cancellation|install]"; exit 2 ;;
esac

signing_args=(CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=)
if [[ -n "${HIRA_SIGNING_TEAM:-}" ]]; then
  signing_args=("DEVELOPMENT_TEAM=$HIRA_SIGNING_TEAM")
fi

xcodebuild "${signing_args[@]}" -project "$project_root/Hira.xcodeproj" \
  -scheme "Hira Acceptance Fixture" \
  -configuration Debug \
  -destination "platform=macOS" \
  -derivedDataPath "$derived_data_dir" \
  REGISTER_WITH_LAUNCH_SERVICES=NO \
  build

deployment_dir="$(mktemp -d "$products_dir/.fixture-deploy.XXXXXX")"
trap 'rm -rf "$deployment_dir"' EXIT
/usr/bin/ditto --noqtn "$built_app" "$deployment_dir/Hira Acceptance Fixture.app"
codesign --verify --deep --strict --verbose=2 "$deployment_dir/Hira Acceptance Fixture.app"

pkill -x "Hira Acceptance Fixture" 2>/dev/null || true
if [[ -e "$stable_app" ]]; then
  mv "$stable_app" "$deployment_dir/Hira Acceptance Fixture.previous.app"
fi
mv "$deployment_dir/Hira Acceptance Fixture.app" "$stable_app"
codesign --verify --deep --strict --verbose=2 "$stable_app"
if [[ "$mode" == "install" ]]; then
  # Register without launching so native workflows can resolve the fixture as an open-with target.
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$stable_app"
  echo "Installed disposable fixture at: $stable_app"
  exit 0
fi
open -n "$stable_app" --args --mode "$mode"
echo "Launched disposable $mode fixture from: $stable_app"
