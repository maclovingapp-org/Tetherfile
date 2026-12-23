#!/bin/zsh
# Builds Tetherfile (Debug unless --release) into ~/Library/Developer/Xcode/DerivedData/Tetherfile-local
# (never inside this folder: it is on an SMB drive, which breaks code signing). Prints the app's path.
set -euo pipefail
ROOT="${0:A:h:h}"
CONFIG=Debug
[[ "${1:-}" == "--release" ]] && CONFIG=Release
DERIVED="$HOME/Library/Developer/Xcode/DerivedData/Tetherfile-local"
cd "$ROOT"
command -v xcodegen >/dev/null && xcodegen generate --quiet
run=(xcodebuild -project Tetherfile.xcodeproj -scheme Tetherfile -configuration "$CONFIG" -derivedDataPath "$DERIVED" \
     -destination 'platform=macOS,arch=arm64' -allowProvisioningUpdates build)
mkdir -p "$DERIVED"
LOG="$DERIVED/last-build.log"
if [[ -x "$SLOT" ]]; then "$SLOT" Tetherfile -- "${run[@]}" > "$LOG" 2>&1 || { grep -E "error:" "$LOG" | sort -u >&2; echo "Build failed: $LOG" >&2; exit 1; }
else "${run[@]}" > "$LOG" 2>&1 || { grep -E "error:" "$LOG" | sort -u >&2; echo "Build failed: $LOG" >&2; exit 1; }
fi
warnings=$( { grep -E "^/.*warning:" "$LOG" || true; } | { grep -v appintents || true; } | sort -u | wc -l | tr -d ' ')
echo "Built $CONFIG ($warnings warnings): $DERIVED/Build/Products/$CONFIG/Tetherfile.app"
