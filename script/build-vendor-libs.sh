#!/bin/zsh
# Builds the two LGPL libraries Tetherfile links dynamically (libusb and libmtp) from the source
# releases in Vendor/src, for Apple silicon and macOS 26, and puts the dylibs in Vendor/lib and the
# headers in Vendor/include. The results are committed, so ordinary app builds never run this.
# Run it again only to update a library (change the versions below and the tarballs in Vendor/src).
#
# Builds outside the repository (this folder is on an SMB drive) in ~/Library/Developer/Tetherfile-vendor.
set -euo pipefail
ROOT="${0:A:h:h}"
LIBUSB=libusb-1.0.29
LIBMTP=libmtp-1.1.22
WORK="$HOME/Library/Developer/Tetherfile-vendor"
PREFIX="$WORK/prefix"
rm -rf "$WORK" && mkdir -p "$WORK" "$PREFIX"

export MACOSX_DEPLOYMENT_TARGET=26.0
export CFLAGS="-arch arm64 -mmacosx-version-min=26.0 -O2"
export LDFLAGS="-arch arm64 -mmacosx-version-min=26.0 -Wl,-headerpad_max_install_names"
export PKG_CONFIG_PATH="$PREFIX/lib/pkgconfig"
export PKG_CONFIG_LIBDIR="$PREFIX/lib/pkgconfig"
JOBS=$(sysctl -n hw.ncpu)

cd "$WORK"
tar xjf "$ROOT/Vendor/src/$LIBUSB.tar.bz2"
tar xzf "$ROOT/Vendor/src/$LIBMTP.tar.gz"

( cd "$LIBUSB" && ./configure --prefix="$PREFIX" --host=aarch64-apple-darwin --disable-static --enable-shared >/dev/null 2>&1 && make -j"$JOBS" >/dev/null 2>&1 && make install >/dev/null 2>&1 )
( cd "$LIBMTP" && ./configure --prefix="$PREFIX" --host=aarch64-apple-darwin --disable-static --enable-shared \
    --disable-mtpz --disable-doxygen >/dev/null && make -j"$JOBS" -C src >/dev/null 2>&1 && make -C src install >/dev/null 2>&1 \
    && install -m 644 libmtp.pc "$PREFIX/lib/pkgconfig/" 2>/dev/null || true )

usb=$(cd "$PREFIX/lib" && ls libusb-1.0.*.dylib | grep -v '^libusb-1.0.dylib$' | head -1)
mtp=$(cd "$PREFIX/lib" && ls libmtp.*.dylib | grep -v '^libmtp.dylib$' | head -1)
rm -f "$ROOT"/Vendor/lib/*.dylib(N)
cp "$PREFIX/lib/$usb" "$ROOT/Vendor/lib/$usb"
cp "$PREFIX/lib/$mtp" "$ROOT/Vendor/lib/$mtp"
chmod 644 "$ROOT"/Vendor/lib/*.dylib
install_name_tool -id "@rpath/$usb" "$ROOT/Vendor/lib/$usb"
install_name_tool -id "@rpath/$mtp" "$ROOT/Vendor/lib/$mtp"
old=$(otool -L "$ROOT/Vendor/lib/$mtp" | awk '/libusb/ {print $1}')
install_name_tool -change "$old" "@rpath/$usb" "$ROOT/Vendor/lib/$mtp"

# Link against the versioned files directly (no symlinks: this folder is on SMB).

mkdir -p "$ROOT/Vendor/include/CLibMTP"
cp "$PREFIX/include/libmtp.h" "$ROOT/Vendor/include/CLibMTP/libmtp.h"
cp "$PREFIX/include/libusb-1.0/libusb.h" "$ROOT/Vendor/include/CLibMTP/libusb.h"
for f in "$ROOT"/Vendor/lib/*.dylib; do echo "$f: $(lipo -archs "$f")"; done
otool -L "$ROOT/Vendor/lib/$mtp"
echo "Built $LIBUSB and $LIBMTP into Vendor/lib"
