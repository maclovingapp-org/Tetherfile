import AppKit
import SwiftUI
import TetherfileCore

/// A page for a state that needs the person: a symbol, a title, one sentence, numbered steps and actions.
/// A leading-aligned column, never a centred wall of text.
struct StatusPage<Actions: View>: View {
    var glyph: Glyph
    var tone: Color = Palette.accent
    var title: String
    var message: String
    var steps: [String] = []
    var note: String?
    @ViewBuilder var actions: Actions

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                GlyphView(glyph, size: 34, color: tone)
                    .frame(width: 44, height: 44, alignment: .leading)
                VStack(alignment: .leading, spacing: 6) {
                    Text(title)
                        .font(.title)
                        .accessibilityAddTraits(.isHeader)
                    Text(message)
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !steps.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Image(systemName: "\(index + 1).circle.fill")
                                    .font(.system(size: 16))
                                    .foregroundStyle(Palette.accent)
                                    .accessibilityHidden(true)
                                Text(step)
                                    .font(.body)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .accessibilityElement(children: .combine)
                            .accessibilityLabel("Step \(index + 1): \(step)")
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Palette.hover.opacity(0.5), in: RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
                }
                if Actions.self != EmptyView.self {
                    HStack(spacing: 8) { actions }
                        .controlSize(.large)
                }
                if let note {
                    Text(note)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: 460, alignment: .leading)
            .padding(.horizontal, 48)
            .padding(.vertical, 32)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Nothing plugged in.
struct NoDevicePage: View {
    var body: some View {
        Screen {
            BarTitle(title: "Tetherfile", subtitle: "No phone connected")
            Spacer(minLength: 8)
            TransfersToggle()
        } content: {
            StatusPage(
                glyph: .cable,
                title: "Plug in your phone",
                message: "Connect an Android phone or tablet with a USB cable that carries data. It appears in the sidebar.",
                steps: [
                    "Unlock the phone.",
                    "If the phone asks to allow access to its data, tap Allow.",
                    "If nothing appears, pull down the phone's notifications, tap the USB notice and choose File transfer.",
                ],
                note: "Some cables only charge. If the phone never appears, try another cable or port."
            ) { EmptyView() }
        }
    }
}

/// The selected device, in whatever state it is in.
struct DeviceView: View {
    @Environment(AppModel.self) private var model
    let tab: DeviceTab

    var body: some View {
        if tab.status == .ready {
            BrowserView(tab: tab)
        } else {
            Screen {
                BarTitle(title: tab.name, subtitle: tab.status.label)
                Spacer(minLength: 8)
                TransfersToggle()
            } content: {
                page
            }
        }
    }

    @ViewBuilder private var page: some View {
        switch tab.status {
        case .ready:
            EmptyView()
        case .connecting:
            StatusPage(glyph: tab.isTablet ? .tablet : .phone, title: "Opening \(tab.name)", message: "Starting a file transfer session. This takes a moment on some phones.") {
                ProgressView().controlSize(.small).accessibilityLabel("Connecting")
            }
        case .locked:
            StatusPage(
                glyph: .lock, tone: Palette.warning, title: "Unlock \(tab.name)",
                message: "The phone is connected but locked, so it isn't sharing its files yet.",
                steps: ["Unlock the phone.", "If it asks to allow access to phone data, tap Allow."],
                note: "Tetherfile opens the phone as soon as it's unlocked."
            ) { EmptyView() }
        case .chargingOnly:
            StatusPage(
                glyph: .cable, tone: Palette.warning, title: "Choose File transfer on \(tab.name)",
                message: "The phone is set to charging only, so it isn't sharing its files.",
                steps: [
                    "On the phone, pull down from the top of the screen to see notifications.",
                    "Tap the notice about USB, such as “Charging this device via USB”.",
                    "Choose File transfer.",
                ],
                note: "Tetherfile connects as soon as you do."
            ) { EmptyView() }
        case let .busy(holders):
            StatusPage(
                glyph: .busy, tone: Palette.warning, title: "Another app is using \(tab.name)",
                message: holders.isEmpty
                    ? "macOS's photo import service or another app took the phone first. Only one app can use a phone at a time."
                    : "Only one app can use a phone at a time. \(ListFormatter.localizedString(byJoining: holders)) may be holding it.",
                steps: holders.isEmpty
                    ? ["Close Photos, Image Capture or Preview if one of them is importing.", "Unplug the phone and plug it in again."]
                    : ["Quit \(ListFormatter.localizedString(byJoining: holders)).", "Click Try Again."],
                note: "Tetherfile also tries again when one of those apps quits."
            ) {
                Button("Try Again") { model.connect(tab) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        case let .failed(message):
            StatusPage(glyph: .warning, tone: Palette.danger, title: "Can't open \(tab.name)", message: message,
                       steps: ["Unlock the phone and check it's set to File transfer.", "Unplug it and plug it in again."]) {
                Button("Try Again") { model.connect(tab) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        case .unplugged:
            StatusPage(
                glyph: .cable, tone: Palette.danger, title: "\(tab.name) was disconnected",
                message: tab.interruptedCount > 0
                    ? "\(ByteFormat.count(tab.interruptedCount, "transfer")) stopped. Unfinished copies were removed from this Mac; anything already copied is complete."
                    : "The phone isn't connected any more.",
                note: "Plug it in again to carry on. Retry stopped transfers in the transfers panel."
            ) {
                Button("Close") { model.closeTab(tab) }
            }
        case .ejected:
            StatusPage(glyph: .check, tone: Palette.ok, title: "\(tab.name) is safe to unplug",
                       message: "Tetherfile has ended its session with the phone.") {
                Button("Connect Again") { model.connect(tab) }
                Button("Close") { model.closeTab(tab) }
            }
        }
    }
}
