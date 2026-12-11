// swift-tools-version: 6.4
// AI Reader. Build with ./build.sh (assembles build/AI Reader.app).

import PackageDescription

let strict: [SwiftSetting] = [
    .enableUpcomingFeature("ExistentialAny"),
]

let package = Package(
    name: "AIReader",
    platforms: [.macOS("27.0")],
    products: [
        .executable(name: "AIReader", targets: ["AIReader"]),
        .executable(name: "GlossarShare", targets: ["GlossarShare"]),
    ],
    targets: [
        // The app: SwiftUI, main-actor by default.
        .executableTarget(
            name: "AIReader",
            dependencies: ["ReaderCore"],
            path: "Sources/AIReader",
            swiftSettings: strict + [.defaultIsolation(MainActor.self)]
        ),
        // Pure Swift, no SwiftUI: context building, providers, SSE parsing. Unit-tested.
        .target(
            name: "ReaderCore",
            path: "Sources/ReaderCore",
            swiftSettings: strict
        ),
        // Share → Glossar (Stage 6): build.sh wraps this binary into Glossar.app/Contents/PlugIns/GlossarShare.appex.
        // Its entry point is NSExtensionMain, like an Xcode-built app extension.
        .executableTarget(
            name: "GlossarShare",
            path: "Extensions/GlossarShare",
            exclude: ["Info.plist", "GlossarShare.entitlements"],
            swiftSettings: strict + [.defaultIsolation(MainActor.self)],
            linkerSettings: [.unsafeFlags(["-Xlinker", "-e", "-Xlinker", "_NSExtensionMain"])]
        ),
        .testTarget(
            name: "ReaderCoreTests",
            dependencies: ["ReaderCore"],
            path: "Tests/ReaderCoreTests",
            resources: [.copy("Fixtures")],
            swiftSettings: strict
        ),
    ]
)
