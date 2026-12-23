import AppKit
import Testing
import TetherfileCore
@testable import Tetherfile

/// App-level checks for the native look: every SF Symbol exists on this macOS, the window-profile and
/// nested-shape relationships hold, file icons come from the system, and no interface font is bundled.
@MainActor
@Suite struct NativeDesignTests {
    @Test func everySymbolExists() {
        for glyph in Glyph.allCases {
            #expect(NSImage(systemSymbolName: glyph.symbolName, accessibilityDescription: nil) != nil, "missing symbol \(glyph.symbolName)")
        }
        for step in 1...3 {
            #expect(NSImage(systemSymbolName: "\(step).circle.fill", accessibilityDescription: nil) != nil)
        }
    }

    @Test func windowProfileMetrics() {
        #expect(Metrics.sidebarWidth == 228)
        #expect(Metrics.containerMargin == 12)
        #expect(Metrics.containerRadius == 12)
        #expect(Metrics.barControlHeight == 36)
        #expect(Metrics.trafficLightsInset == 46)
    }

    @Test func compactSidebarScale() {
        #expect(Metrics.sidebarRowHeight == 28)
        #expect(Metrics.sidebarSymbolSize == 14)
        #expect(Metrics.sidebarIconColumn == 18)
        #expect(Metrics.sidebarIconGap == 8)
        #expect(Metrics.sidebarRowRadius == 8)
        #expect(Metrics.sidebarInset == 12)
    }

    @Test func nestedShapes() {
        // A bar button's hover capsule sits the same inset from the top, bottom and ends of its 36 pt capsule.
        let buttonHeight = Metrics.barControlHeight - 2 * Metrics.barGroupInset
        #expect(buttonHeight == 30)
        // Transfer cards inset 8 pt inside the 18 pt inspector use a 10 pt radius.
        #expect(Metrics.innerRadius(outer: Metrics.inspectorRadius, inset: 8) == 10)
        #expect(Metrics.innerRadius(outer: 4, inset: 8) == 0)
    }

    @Test func fileIconsComeFromTheSystem() {
        let folder = ObjectInfo(id: 1, parentID: 0, storageID: 1, name: "DCIM", size: 0, modified: nil, isFolder: true)
        let photo = ObjectInfo(id: 2, parentID: 0, storageID: 1, name: "PXL_1.jpg", size: 10, modified: nil, isFolder: false)
        #expect(FileIcon.image(for: folder).size.width > 0)
        #expect(FileIcon.image(for: photo).size.width > 0)
    }

    @Test func noBundledInterfaceFont() {
        #expect(Bundle.main.url(forResource: "PlusJakartaSans", withExtension: "ttf") == nil)
    }
}
