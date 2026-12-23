import AppKit
import MaclovingKit
import MaclovingOnboarding
import Quartz
import SwiftUI
import TetherfileCore

/// Tetherfile's name and slug in one place (the name had a web search for clashes, not a trademark
/// search, so it may change).
enum TetherfileIdentity {
    static let name = "Tetherfile"
    static let slug = "tetherfile"
}

@main
struct TetherfileApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var macloving = Macloving(appSlug: TetherfileIdentity.slug)

    var body: some Scene {
        Window(TetherfileIdentity.name, id: "main") {
            MainWindow()
                .environment(delegate.model)
                .frame(minWidth: Metrics.minWindow.width, minHeight: Metrics.minWindow.height)
                .onAppear {
                    delegate.showOnboardingIfNeeded()
                    #if DEBUG
                    DebugAutomation.windowAppeared()
                    #endif
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultLaunchBehavior(.presented)
        .defaultSize(width: 1180, height: 740)
        .windowResizability(.contentMinSize)
        .commands {
            MaclovingCommands(macloving: macloving)
            TetherfileCommands(model: delegate.model)
            // The sidebar is always visible: no Show/Hide Sidebar command.
            CommandGroup(replacing: .sidebar) {}
            CommandGroup(after: .help) {
                Button(MaclovingOnboarding.welcomeTitle) { delegate.showOnboarding() }
            }
        }

        Settings {
            SettingsView()
                .environment(delegate.model)
        }
        .windowResizability(.contentSize)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model: AppModel

    override init() {
        model = AppModel(mode: Self.launchMode())
        super.init()
    }

    /// Fixture mode (Debug builds only): `-fixture Sample` or `-fixture /path/session.json`.
    private static func launchMode() -> AppModel.Mode {
        if isTestHost, let session = try? RecordedSession.bundled("Sample") { return .fixture(session) }
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: "-fixture"), index + 1 < arguments.count {
            let name = arguments[index + 1]
            let session = name.hasSuffix(".json") ? try? RecordedSession.load(from: URL(fileURLWithPath: name)) : try? RecordedSession.bundled(name)
            if let session { return .fixture(session) }
        }
        #endif
        return .usb
    }

    /// Running as the host for unit tests: no windows, no onboarding, no USB.
    static var isTestHost: Bool { ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil }

    func applicationWillFinishLaunching(_ notification: Notification) {
        if Self.isTestHost { NSApp.setActivationPolicy(.prohibited) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if Self.isTestHost { return }
        model.start()
        #if DEBUG
        DebugAutomation.runIfRequested(model: model, delegate: self)
        #endif
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let running = model.queue.items.filter { $0.state.isActive }
        guard !running.isEmpty else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Stop \(ByteFormat.count(running.count, "transfer")) and quit?"
        alert.informativeText = "Copies that haven't finished are removed from the Mac. Anything already copied stays."
        alert.addButton(withTitle: "Stop and Quit")
        alert.addButton(withTitle: "Keep Copying")
        return alert.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        for item in model.queue.items where !item.state.isFinished { model.queue.cancel(item) }
        // Quick Look copies are temporary.
        model.previews.clear()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    // MARK: Quick Look panel control (the app delegate is in the responder chain)

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = QuickLookController.shared
            panel.delegate = QuickLookController.shared
        }
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = nil
            panel.delegate = nil
        }
    }

    // MARK: Onboarding

    func showOnboardingIfNeeded() {
        if Self.isTestHost { return }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-skipOnboarding") { return }
        #endif
        MaclovingOnboarding.showIfNeeded(style: Onboarding.style) { Onboarding.pages() }
    }

    func showOnboarding() {
        MaclovingOnboarding.show(style: Onboarding.style) { Onboarding.pages() }
    }
}
