# Permissions

Tetherfile needs **no macOS privacy permissions** (no Accessibility, Full Disk Access, Photos, Camera, Files and
Folders prompts or anything else in Privacy & Security). It needs no administrator rights, no helper, no kernel
extension and no change to system security settings.

It runs with the **Hardened Runtime** and **without the App Sandbox** (owner decision, 14 Nov 2026; DECISIONS.md,
item 1). `Config/Tetherfile.entitlements` is empty: outside the sandbox nothing Tetherfile does needs an
entitlement.

| Capability | How | Notes |
|---|---|---|
| Talk to phones over USB | IOKit user clients (libusb/libmtp) | Not limited by the Hardened Runtime. No prompt |
| Files you drag in, drop out, or pick in a panel | Ordinary file access | macOS may ask once before the first write into Desktop, Documents, Downloads or a removable drive (Files and Folders) |
| Remember the Import Photos folder you chose | A plain bookmark in UserDefaults | |
| Save imports to ~/Pictures/Tetherfile | Ordinary file access | Pictures isn't a protected folder. No prompt |
| Check for and install updates | Sparkle through MaclovingKit | Outgoing HTTPS to macloving.app only |

Not used: Photos library access (Import Photos copies files into folders, it doesn't touch the Photos library),
network server, camera, microphone, location, Apple Events, launch at login, notifications.

The other apps that may hold a phone are found with `NSWorkspace.runningApplications`, which needs no permission.
Tetherfile never quits or kills another process.
