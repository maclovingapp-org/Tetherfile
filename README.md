<p align="center">
  <a href="https://macloving.app/apps/tetherfile"><img src="docs/icon.png" width="128" height="128" alt="Tetherfile app icon"></a>
</p>

<h1 align="center">Tetherfile for Mac</h1>

<p align="center"><strong>Move files between your Mac and an Android phone or tablet over a USB cable.</strong></p>

<p align="center">
  <img alt="macOS: 26+" src="https://img.shields.io/badge/macOS-26%2B-1f6feb">
  <img alt="Mac: Apple silicon" src="https://img.shields.io/badge/Mac-Apple%20silicon-444">
  <img alt="License: GPL-3.0" src="https://img.shields.io/badge/License-GPL--3.0-2ea043">
  <img alt="Price: Free" src="https://img.shields.io/badge/Price-Free-8957e5">
</p>

<p align="center">
  <a href="https://macloving.app/download/tetherfile"><strong>Download</strong></a> ·
  <a href="https://macloving.app/apps/tetherfile">Website</a> ·
  <a href="#features">Features</a> ·
  <a href="#questions">Questions</a> ·
  <a href="https://macloving.app/support">Support</a>
</p>

Browse an Android phone's storage and SD card on your Mac, drag files both ways, and import new photos in one step.

<!-- screenshot: docs/screenshot-light.png and docs/screenshot-dark.png go here once they exist -->

## What it does

Tetherfile moves files between a Mac and an Android phone or tablet over a USB cable. Plug in the phone and it appears as a ticket at the top of the window, with its storage used shown on the stub. Browse its internal storage and SD card as a list or as icons, and drag files and folders to Finder and back.

Copies run in a transfer queue with progress, time left, pause, cancel and retry, and files over 4 GB work. A copy from the phone is kept in a hidden file until its size matches, so a pulled cable never leaves a half-copied file on your Mac. Import Photos finds the camera folders and copies only what is new since the last import, into folders by date.

When the phone is locked, set to charging only, or in use by another app, Tetherfile says so and shows what to do. Several phones can be connected at once, each with its own ticket.

Use it to:

- Copy photos, videos and documents off an Android phone without extra software on the phone
- Put music, documents or a large video onto a phone or tablet by dragging it in
- Bring in only the new photos from your phone, sorted into folders by date
- Browse and tidy a phone's SD card from your Mac

## Features

- **Drag both ways:** Drag files and folders from Finder to the phone and from the phone to Finder. Copy and paste works between folders and between phones.
- **Browse like Finder:** List or icon view with thumbnails for photos, a path bar, sorting, type-to-select and search through a folder and everything inside it.
- **A transfer queue you can trust:** Progress from the measured speed, time left, pause, cancel and retry. Files over 4 GB and folders with thousands of files work.
- **Safe copies:** Copies from the phone are renamed into place only after the size matches. Copies to the phone are size-checked on the phone afterwards. A pulled cable leaves nothing partial on the Mac.
- **Name clashes handled:** When a name is already taken, choose Replace, Keep Both or Skip right in the transfer row, for one file or for all of them.
- **Import Photos:** Finds the phone's camera folders, shows what is new since the last import and copies it into folders by year and day, year and month, or one folder.
- **Several phones at once:** Each phone or tablet gets its own ticket, with internal storage and SD card listed separately.
- **Clear help when the phone needs you:** Plain pages for a locked phone, a phone set to charging only, or a phone another app is using, and a Disconnect button that tells you when it is safe to unplug.
- **Quick Look and everyday edits:** Press Space to preview a phone file. New Folder, Rename with Undo, and Delete that always confirms how many items it will remove.

## Install

1. [Download Tetherfile](https://macloving.app/download/tetherfile) from macloving.app.
2. Open the disk image and drag Tetherfile to Applications.
3. Open it. Tetherfile checks macloving.app for updates and installs them when you agree.

The download is signed and notarized by Apple. It's free, with no Macloving account.

## Requirements

- macOS 26 or later
- A Mac with Apple silicon
- An Android phone or tablet and a USB cable that carries data (some cables only charge).
- On the phone, unlock it and choose File transfer in its USB notification.

### Permissions

| Permission | Why |
| --- | --- |
| Files and Folders | macOS may ask once, the first time you copy from your phone into Desktop, Documents, Downloads or an external drive. Tetherfile needs nothing else: no Accessibility, Full Disk Access or Photos access. |

## Privacy

- **Network:** Tetherfile connects only to macloving.app, to check for updates and to send a problem report if you choose to send one.
- **Your data:** Files stay on your Mac and your phone; nothing is uploaded or indexed. Tetherfile keeps a record of which photos it imported from each phone (folder, name, size and date) so it can offer only new ones, plus thumbnails and temporary Quick Look copies on your Mac. You can clear all of them in Settings. No account, no tracking.

Read the full [privacy policy](https://macloving.app/privacy).

## Questions

### My phone is plugged in but doesn't appear. What do I do?

Unlock the phone and choose File transfer in its USB notification. If it still doesn't appear, try a different cable, since some cables only charge. If Photos or Image Capture is using the phone, Tetherfile tells you and offers Try Again once you quit that app.

### Does it work with iPhone?

No. Tetherfile is for Android phones and tablets, which share files over USB using MTP.

### What happens if the cable comes out during a copy?

The copy stops and nothing half-copied is left on your Mac. Plug the phone in again and press Retry to finish it. A copy to the phone that stopped part-way is removed, or offered for removal when the phone reconnects.

### Is deleting on the phone permanent?

Yes. Phones have no Trash over USB, so Tetherfile always asks first and shows how many items will be deleted.

### Where can I get the source of the open-source libraries?

Tetherfile uses libmtp and libusb under the GNU LGPL. Write to macloving.app/support and we'll send you their source code.

## Build from source

You need Xcode 27 or later.

```bash
git clone https://github.com/maclovingapp-org/Tetherfile.git
cd Tetherfile
open Tetherfile.xcodeproj
```

Pick the **Tetherfile** scheme, choose your own team under Signing & Capabilities, and press Run.

[docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) explains how the code is laid out and tested.

## Help and contributing

- Found a bug or have an idea? [Open an issue](https://github.com/maclovingapp-org/Tetherfile/issues).
- Want to send a change? Read [CONTRIBUTING.md](CONTRIBUTING.md) first.
- Found a security problem? Please report it privately. [SECURITY.md](SECURITY.md) explains how.

## More free Mac apps from Macloving

- [ArchiveKit](https://macloving.app/apps/archivekit): A focused archive studio for the Mac.
- [DietPDF](https://macloving.app/apps/dietpdf): Make PDFs smaller without losing what matters.
- [Maestro PDF](https://github.com/maclovingapp-org/maestropdf): Read, edit and sign PDFs, all on your Mac.
- [Mountwell](https://github.com/maclovingapp-org/Mountwell): Put S3 buckets, SFTP servers and WebDAV shares in Finder's sidebar and work with them like a drive.

See [all apps](https://macloving.app/apps).

## License

Tetherfile is released under the [GPL-3.0 license](LICENSE). Third-party parts keep their own licenses.

The Macloving and Tetherfile names, logos and icons are not covered by that license. Please use your own if you publish a changed version.

© 2026 Macloving, a Space Cherries LLC product.
