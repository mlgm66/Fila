#!/usr/bin/env bash
set -euo pipefail

[[ $# == 1 || $# == 2 ]] || { echo 'usage: test-keyboard-paste.sh <simulator Fila.app> [iOS version]' >&2; exit 64; }
app=$1
version=${2:-27.2}
root=$(cd "$(dirname "$0")/.." && pwd)
bash "$root/Scripts/verify-simulator.sh" "$app"

work=$(mktemp -d "${TMPDIR:-/tmp}/fila-keyboard.XXXXXXXX")
device=
cleanup() {
    if [[ -n "$device" ]]; then
        xcrun simctl shutdown "$device" || true
        xcrun simctl delete "$device"
    fi
    rm -rf "$work"
}
trap cleanup EXIT
device=$(xcrun simctl create "$(basename "$work")" com.apple.CoreSimulator.SimDeviceType.iPhone-15 \
    "com.apple.CoreSimulator.SimRuntime.iOS-${version//./-}")
xcrun simctl boot "$device"
xcrun simctl bootstatus "$device"
xcrun simctl install "$device" "$app"
docs="$(xcrun simctl get_app_container "$device" com.mlgm.fila data)/Documents"
[[ "$docs" == *"/$device/data/Containers/Data/Application/"*"/Documents" && -d "$docs" ]] || exit 1

mkdir "$docs/PasteFolder" "$docs/PasteTarget" "$docs/PasteTarget/PasteFolder"
echo incoming > "$docs/Move.txt"
echo existing > "$docs/PasteTarget/Move.txt"
echo ready > "$docs/PasteTarget/Destination.txt"
echo new > "$docs/PasteFolder/New.txt"
echo old > "$docs/PasteTarget/PasteFolder/Old.txt"
cp -R "$docs" "$work/original"

status=0
xcodebuild -project "$root/Tests/KeyboardPaste.xcodeproj" -scheme KeyboardPaste \
    -derivedDataPath "$work/DerivedData" -destination "platform=iOS Simulator,id=$device" \
    -parallel-testing-enabled NO IPHONEOS_DEPLOYMENT_TARGET="$version" test || status=$?
diff -r "$work/original" "$docs"
echo "Paste fixtures unchanged on iOS $version"
exit "$status"
