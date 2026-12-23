#!/bin/zsh
# Tetherfile is Apple silicon only (ARCHS = arm64), but Sparkle's Swift package and Xcode's Swift
# back-deployment libraries (libswiftCompatibilitySpan.dylib) come as Universal binaries. Xcode copies
# the Swift libraries after every build phase, so this runs as the Tetherfile scheme's build post-action,
# once the app is built and signed: it thins every embedded Mach-O to arm64, then
# re-signs what it touched and the app, innermost first, keeping identifiers, entitlements, flags and
# the hardened runtime. The release's Developer ID export re-signs everything again.
#
#   thin-frameworks.sh [path/to/Tetherfile.app]   default: the build's product
set -euo pipefail
APP="${1:-${TARGET_BUILD_DIR}/${FULL_PRODUCT_NAME}}"
FRAMEWORKS="$APP/Contents/Frameworks"
[ -d "$FRAMEWORKS" ] || exit 0

is_macho() { file -b "$1" | grep -q '^Mach-O'; }

thinned=0
while IFS= read -r -d '' f; do
    is_macho "$f" || continue
    [ "$(lipo -archs "$f")" = arm64 ] && continue
    lipo "$f" -thin arm64 -output "$f.thin"
    mv "$f.thin" "$f"
    thinned=1
done < <(find "$FRAMEWORKS" -type f -print0)
[ "$thinned" = 1 ] || exit 0

# Everything that carries its own signature: bundles, plus loose executables and dylibs that are
# not a bundle's main executable (Sparkle's Autoupdate, libswift*.dylib).
targets=()
while IFS= read -r -d '' f; do targets+=("$f"); done \
    < <(find "$FRAMEWORKS" -type d \( -name '*.framework' -o -name '*.app' -o -name '*.xpc' \) -print0)
while IFS= read -r -d '' f; do
    is_macho "$f" || continue
    [[ "$f" == */Contents/MacOS/* ]] && continue
    if [[ "$f" == *.framework/Versions/*/* ]]; then
        fw="${f%%.framework/Versions/*}"
        [[ "$f" == "$fw.framework/Versions/"*"/${fw:t}" ]] && continue
    fi
    targets+=("$f")
done < <(find "$FRAMEWORKS" -type f -print0)

# The identity the app was signed with ("-" for ad-hoc builds).
identity=$(codesign -dvv "$APP" 2>&1 | sed -n 's/^Authority=//p' | head -1)
[ -n "$identity" ] || identity=-
timestamp=()
[ "$identity" = - ] || timestamp=(--timestamp)

{ for t in "${targets[@]}"; do print -r -- "${#t//[^\/]/} $t"; done | sort -rn | cut -d' ' -f2-; print -r -- "$APP"; } |
    while IFS= read -r t; do
        codesign --force --sign "$identity" "${timestamp[@]}" \
            --preserve-metadata=identifier,entitlements,flags,runtime "$t"
    done
codesign --verify --deep --strict "$APP"
echo "Thinned the embedded frameworks to arm64 and re-signed $APP"
