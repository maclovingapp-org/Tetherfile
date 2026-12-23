#!/bin/zsh
# Runs every automated check that doesn't need the screen:
#   1. TetherfileCore's Swift Testing suite (fixture phones: transfers, journeys, import, worker, cable pulls)
#   2. The app's unit tests (design tokens' contrast, glyphs, font)
#   --journeys   also launches the app hidden with the fixture and runs the acceptance journeys inside it
#   TETHERFILE_BIG=1 makes the round-trip test use a real 6 GB file (needs ~13 GB free).
set -euo pipefail
ROOT="${0:A:h:h}"
DERIVED="$HOME/Library/Developer/Xcode/DerivedData/Tetherfile-local"
echo "▸ Core tests"
(cd "$ROOT/Packages/TetherfileCore" && swift test --scratch-path "$DERIVED/core" 2>&1 | grep -E "✔ Suite|✘|Test run|error:" )
echo "▸ App tests"
cd "$ROOT"
"$SLOT" Tetherfile -- xcodebuild -project Tetherfile.xcodeproj -scheme Tetherfile -derivedDataPath "$DERIVED" \
  -destination 'platform=macOS,arch=arm64' -allowProvisioningUpdates test 2>&1 | grep -E "✔|✘|Test run|passed|failed|error:" | tail -20
if [[ "${1:-}" == "--journeys" ]]; then
  echo "▸ Acceptance journeys in the running app (fixture, hidden, no input events)"
  "$ROOT/script/build.sh" >/dev/null
  REPORT="${TMPDIR:-/tmp/}tetherfile-journeys.txt"
  rm -f "$REPORT"
  open -g -j -n -W "$DERIVED/Build/Products/Debug/Tetherfile.app" --args -fixture Sample -skipOnboarding -journeys "$REPORT"
  cat "$REPORT"
  ! grep -q "^FAIL" "$REPORT"
fi
