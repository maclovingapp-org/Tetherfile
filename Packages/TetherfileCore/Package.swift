// swift-tools-version: 6.2
import PackageDescription

// Tetherfile's domain logic: device sessions, the per-device operation worker, listing cache, the
// transfer queue, photo import and the recorded-session fixture transport. No interface code and no
// libmtp here: the app supplies the real MTP transport (App/Sources/MTP) behind `DeviceTransport`.
let package = Package(
    name: "TetherfileCore",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "TetherfileCore", targets: ["TetherfileCore"]),
    ],
    targets: [
        .target(
            name: "TetherfileCore",
            resources: [.copy("Resources/Fixtures")],
            swiftSettings: [.swiftLanguageMode(.v6), .enableUpcomingFeature("NonisolatedNonsendingByDefault")]
        ),
        .testTarget(
            name: "TetherfileCoreTests",
            dependencies: ["TetherfileCore"],
            swiftSettings: [.swiftLanguageMode(.v6), .enableUpcomingFeature("NonisolatedNonsendingByDefault")]
        ),
    ]
)
