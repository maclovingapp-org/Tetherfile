# Licences

Tetherfile: GPL-3.0 (see LICENSE). © 2026 Macloving, a Space Cherries LLC product.

## Third-party licences

| Component | Version | Licence | How it's used |
|---|---|---|---|
| libmtp | 1.1.22 | GNU LGPL 2.1 or later | Dynamically linked (`Contents/Frameworks/libmtp.9.dylib`), unmodified. Source: `Vendor/src/libmtp-1.1.22.tar.gz` (https://github.com/libmtp/libmtp), rebuilt by `script/build-vendor-libs.sh` |
| libusb | 1.0.29 | GNU LGPL 2.1 or later | Dynamically linked (`Contents/Frameworks/libusb-1.0.0.dylib`), unmodified. Source: `Vendor/src/libusb-1.0.29.tar.bz2` (https://github.com/libusb/libusb) |
| MaclovingKit | 1.0.0 | MIT, https://github.com/maclovingapp-org/macloving-kit | About window, updates, onboarding |
| Sparkle | 2.x (via MaclovingKit) | MIT | Updates |

LGPL notes: both libraries are shipped as separate, replaceable dylibs loaded through `@rpath`, built from the
unmodified upstream tarballs kept in this repository. Anyone can rebuild them with `script/build-vendor-libs.sh`
and replace the files in the app bundle (re-signing it). The complete source of both libraries is the
unmodified upstream tarballs in `Vendor/src`. The LGPL 2.1 text is in `Vendor/LGPL-2.1.txt`.

SHA-256 of the tarballs:
- `libmtp-1.1.22.tar.gz`: c3fcf411aea9cb9643590cbc9df99fa5fe30adcac695024442973d76fa5f87bc
- `libusb-1.0.29.tar.bz2`: 5977fc950f8d1395ccea9bd48c06b3f808fd3c2c961b44b0c2e6e29fc3a70a85
