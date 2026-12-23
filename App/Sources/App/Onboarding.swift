import MaclovingOnboarding
import SwiftUI

/// First-run onboarding: three pages through the shared MaclovingOnboarding template, in its native style
/// (system font, SF Symbols, the app's real icon). No macOS permissions are needed, so there is no permission page.
@MainActor
enum Onboarding {
    static var style: OnboardingStyle { .native }

    @OnboardingBuilder
    static func pages() -> [OnboardingPage] {
        OnboardingPage.welcome(
            title: "Welcome to Tetherfile",
            message: "Move files between this Mac and an Android phone or tablet over a USB cable.",
            items: [
                OnboardingItem(symbol: "arrow.left.arrow.right", title: "Drag both ways", detail: "Between the phone and Finder, folders included."),
                OnboardingItem(symbol: "camera", title: "Import Photos", detail: "Brings in only the photos that are new since last time."),
                OnboardingItem(symbol: "smartphone", title: "Several phones at once", detail: "Each one gets its own place in the sidebar."),
            ]
        )
        OnboardingPage.features(
            id: "phone-setup",
            title: "Set up the phone once",
            message: "Phones share files over USB only when you let them.",
            symbol: OnboardingSymbol("cable.connector"),
            items: [
                OnboardingItem(symbol: "cable.connector", title: "Use a cable that carries data", detail: "Some cables only charge."),
                OnboardingItem(symbol: "lock.open", title: "Unlock the phone", detail: "A locked phone doesn't share its files."),
                OnboardingItem(symbol: "smartphone", title: "Choose File transfer", detail: "In the phone's USB notification. Tetherfile shows how if it's needed."),
            ]
        )
        OnboardingPage.done(
            title: "Plug in your phone",
            message: "It appears in the sidebar within a couple of seconds.",
            items: [
                OnboardingItem(symbol: "arrow.down.to.line", title: "Transfers", detail: "Progress, pause and name clashes are in the transfers panel."),
                OnboardingItem(symbol: "eject", title: "Disconnect", detail: "Ends the session so the phone can be unplugged safely."),
            ],
            finishTitle: "Open Tetherfile"
        )
    }
}
