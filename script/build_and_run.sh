#!/bin/zsh
# Builds Tetherfile and launches the real .app bundle.
#   script/build_and_run.sh                 Debug build, real USB phones
#   script/build_and_run.sh --fixture       Debug build with the recorded sample phones (no phone needed)
#   script/build_and_run.sh --release       Release configuration
set -euo pipefail
ROOT="${0:A:h:h}"
CONFIG_FLAG=()
ARGS=()
for arg in "$@"; do
  case "$arg" in
    --release) CONFIG_FLAG=(--release) ;;
    --fixture) ARGS=(-fixture Sample) ;;
    *) echo "Unknown option: $arg" >&2; exit 2 ;;
  esac
done
"$ROOT/script/build.sh" "${CONFIG_FLAG[@]}"
CONFIG=Debug; [[ ${#CONFIG_FLAG[@]} -gt 0 ]] && CONFIG=Release
APP="$HOME/Library/Developer/Xcode/DerivedData/Tetherfile-local/Build/Products/$CONFIG/Tetherfile.app"
osascript -e 'tell application id "com.macloving.tetherfile" to quit' >/dev/null 2>&1 || true
open -n "$APP" --args "${ARGS[@]}"
echo "Launched $APP ${ARGS[*]}"
