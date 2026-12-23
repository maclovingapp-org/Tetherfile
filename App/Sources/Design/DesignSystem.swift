import AppKit
import SwiftUI

// Tetherfile's native macOS look: system fonts, system colours, the system accent and SF Symbols, laid out with
// the Macloving window profile (translucent frame, opaque rounded container, glass controls in the top bar).
// Views take sizes and colours from here, never from literals. docs/design-system.md explains each role.

// MARK: - Colour roles

/// Colour roles, all system colours so light, dark, Increase Contrast and the accent colour follow System Settings.
enum Palette {
    /// Behind the window frame (the translucent material falls back to this).
    static let window = Color(nsColor: .windowBackgroundColor)
    /// The content container, cards and the file list.
    static let container = Color(nsColor: .controlBackgroundColor)
    /// Hairlines.
    static let separator = Color(nsColor: .separatorColor)
    static let label = Color(nsColor: .labelColor)
    static let secondaryLabel = Color(nsColor: .secondaryLabelColor)
    static let tertiaryLabel = Color(nsColor: .tertiaryLabelColor)
    /// Hover fills and progress tracks.
    static let hover = Color(nsColor: .quaternaryLabelColor)
    /// Selection and progress.
    static let accent = Color(nsColor: .controlAccentColor)
    // Status. Always paired with a word or a symbol, never colour alone.
    static let ok = Color(nsColor: .systemGreen)
    static let warning = Color(nsColor: .systemOrange)
    static let danger = Color(nsColor: .systemRed)
    /// The inspector panel: a flat fill inside the container (no glass, no shadow).
    static let inspectorFill = Color(nsColor: .quaternaryLabelColor).opacity(0.6)
}

// MARK: - Type

/// Interface text uses the system font in four sizes only: 11 (`.subheadline`), 13 (`.body`, `.headline`),
/// 15 (`.title3`) and 22 (`.title`). The file list and icon view follow the Text Size setting on top of that.
enum Typeface {
    /// Larger file-list text, from Settings (Default, Large, Larger). An accessibility preference for the list only.
    static var scale: CGFloat {
        switch UserDefaults.standard.integer(forKey: SettingsKey.textSize) {
        case 1: 1.15
        case 2: 1.3
        default: 1
        }
    }

    /// File names in the list and icon view.
    static func listFont(tabular: Bool = false) -> NSFont {
        let size = (13 * scale).rounded()
        return tabular ? .monospacedDigitSystemFont(ofSize: size, weight: .regular) : .systemFont(ofSize: size)
    }

    /// Second columns (date, size, kind) and icon-view captions.
    static func listSecondaryFont(tabular: Bool = false) -> NSFont {
        let size = (11 * scale).rounded()
        return tabular ? .monospacedDigitSystemFont(ofSize: size, weight: .regular) : .systemFont(ofSize: size)
    }
}

// MARK: - Metrics

enum Metrics {
    // Window profile
    static let sidebarWidth: CGFloat = 228
    static let containerMargin: CGFloat = 12
    static let containerRadius: CGFloat = 12
    /// Clearance for the traffic lights at the top of the sidebar.
    static let trafficLightsInset: CGFloat = 46

    // Top bar
    static let barControlHeight: CGFloat = 36
    static let barSpacing: CGFloat = 10
    static let barInsetTop: CGFloat = 14
    static let barInsetSides: CGFloat = 14
    static let barInsetBottom: CGFloat = 10
    /// Space between a bar capsule's edge and the hover surface inside it.
    static let barGroupInset: CGFloat = 3

    // Compact sidebar (shared with the Settings categories)
    static let sidebarRowHeight: CGFloat = 28
    static let sidebarRowRadius: CGFloat = 8
    static let sidebarSymbolSize: CGFloat = 14
    static let sidebarIconColumn: CGFloat = 18
    static let sidebarIconGap: CGFloat = 8
    static let sidebarInset: CGFloat = 12
    static let sidebarRowPadding: CGFloat = 8

    // Inspector (transfers)
    static let inspectorWidth: CGFloat = 320
    static let inspectorRadius: CGFloat = 18
    static let inspectorGutter: CGFloat = 12

    // Content
    static let contentInset: CGFloat = 14
    static let rowHeight: CGFloat = 24
    static let gridItem: CGFloat = 108
    static let cardRadius: CGFloat = 10
    static let minWindow = CGSize(width: 900, height: 540)
    static let settingsSize = CGSize(width: 700, height: 460)
    static let settingsSidebarWidth: CGFloat = 200

    /// The radius of a shape inset uniformly inside another: `max(0, outer - inset)`.
    static func innerRadius(outer: CGFloat, inset: CGFloat) -> CGFloat { max(0, outer - inset) }
}

// MARK: - Motion

enum Motion {
    /// Hover and press feedback.
    static let quick = Animation.easeOut(duration: 0.12)
    /// Panels opening and closing.
    static let standard = Animation.spring(duration: 0.28, bounce: 0.08)

    /// Reduce Motion: no movement.
    @MainActor static func respecting(_ animation: Animation) -> Animation? {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : animation
    }
}

enum SettingsKey {
    static let textSize = "textSize"
    static let conflictChoice = "conflictChoice"
    static let showHiddenFiles = "showHiddenFiles"
    static let importFolderBookmark = "importFolderBookmark"
    static let importLayout = "importLayout"
    static let viewMode = "viewMode"
    static let transfersOpen = "transfersOpen"
}
