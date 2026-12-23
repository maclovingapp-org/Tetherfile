# Working on Tetherfile

## Architecture

```
App/Sources
  App/        TetherfileApp (scenes, menus, Macloving wiring), Commands, Onboarding, Debug (fixture menu, automation)
  Design/     DesignSystem (metrics, colour roles), Components (window frame, top bar, sidebar rows, inspector), Glyphs (SF Symbol map)
  MTP/        LibMTPTransport: libmtp on libusb behind DeviceTransport; IOKit plug/unplug notifications
  Model/      AppModel (devices, queue, settings), DeviceTab, BrowserModel, ImportModel, thumbnails, previews
  Browser/    FileListView (NSTableView), FileGridView (NSCollectionView), drag and drop with file promises
  Views/      Main window and sidebar, browser, status pages, transfers inspector, Import sheet, Settings
Packages/TetherfileCore       domain logic, no interface code, Swift Testing suite
  Device/     DeviceTransport and DeviceConnection protocols, DeviceWorker (one thread per phone), DeviceSession
  Transfers/  TransferQueue, TransferItem, InterruptedCopies
  Import/     PhotoScanner, ImportLedger, ImportLayout
  Fixture/    RecordedSession, FixtureTransport (replays recorded phones), SessionRecorder
Vendor/       libusb 1.0.29 and libmtp 1.1.22: source tarballs, arm64 dylibs, headers, module map
```

- **MTP allows one operation at a time per device.** Each phone has a `DeviceWorker` thread with three lanes:
  browsing first, then thumbnails (newest request first, so the rows on screen win), then transfers. Downloads
  are read in 8 MB chunks (GetPartialObject64) and give browsing a turn between chunks, so folders still open
  during a 6 GB copy; on phones without partial reads, browsing waits and the list says so.
- **Listings are cached** per folder and refreshed after changes made through Tetherfile, or with ⌘R.
- **Transfers**: downloads go to a hidden `.name.tetherfile-part` file and are renamed only when their size
  matches the phone's; uploads are size-checked on the phone afterwards. A pulled cable leaves nothing partial on
  the Mac; a partial upload is removed from the phone, or, if the phone is gone, remembered and offered for
  removal when it reconnects. Pause keeps a download's partial file and resumes from it; pausing an upload stops
  the current file and sends it again on resume (MTP can't resume an upload). After a reconnect, transfers find
  their files again by path, because recent Android versions number files differently on every connection.
- **Outgoing drags use file promises**: Finder gets the file when the copy has finished and been checked.
- **The fixture transport** replays a recorded session (identity, storages, the file tree and how fast the phone
  answered) with generated content: real JPEGs for photos, readable text for notes, deterministic bytes for the
  rest, so copies can be checked byte for byte. It simulates locked phones, charging-only mode, another app
  holding the phone, cable pulls and renumbering. Debug › Record Session saves a real phone's tree (names, sizes
  and dates only) as a new fixture.

## Permissions

Tetherfile asks for no privacy permissions up front. It runs with the Hardened Runtime and without the App
Sandbox (owner decision, 14 Nov 2026), with no entitlements: USB access through IOKit, file access and the
network update check need none outside the sandbox. macOS may ask once before Tetherfile first writes into
Desktop, Documents, Downloads or a removable drive, as it does for any app that isn't sandboxed.

`docs/Permissions.md` has the full table.

## Data locations

- `~/Library/Application Support/Tetherfile/`
  - `ImportHistory/<phone>.json`: which photos were imported from each phone (folder path, name, size, date).
  - `InterruptedCopies.json`: copies to a phone that stopped while it was unreachable, and partial downloads a
    crash may have left (removed at the next launch).
- `~/Library/Caches/com.macloving.tetherfile/`: `Thumbnails/` and `Previews/` (Quick Look copies, removed on
  quit). Both can be cleared in Settings › Storage.
- Settings in the app's UserDefaults.

Nothing from the phone is uploaded or indexed.

## Build and test

```bash
script/build_and_run.sh --fixture
```

```bash
script/test.sh --journeys
```

Requires Xcode 27 (macOS 26 SDK or later) and XcodeGen.

## Troubleshooting

- **The phone doesn't appear.** Use a cable that carries data (some only charge), unlock the phone, and choose
  File transfer in its USB notification. Tetherfile shows a page for a phone set to charging only.
- **"Another app is using the phone".** Only one app can use a phone at a time. Quit Android File Transfer,
  OpenMTP, MacDroid, Image Capture or Photos if they're importing, then click Try Again (Tetherfile also retries
  when one of them quits). macOS's camera import service can grab a phone the moment it's plugged in; unplugging
  and plugging in again usually frees it.
- **The phone shows no files.** It's locked: unlock it and tap Allow if it asks about access to phone data.
- **A folder says "Waiting for the phone".** A transfer is using the phone; the folder lists between chunks.
- **A copy to the phone stopped part-way.** Tetherfile removes the partial file, or offers to when the phone is
  back.

## Licences

Tetherfile © 2026 Macloving. Third-party components and their licences: LICENSES.md.
