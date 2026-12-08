// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "Granular",
    platforms: [
        .macOS(.v26),
        .iOS(.v26)
    ],
    products: [
        .library(name: "GranularCore", targets: ["GranularCore"]),
        .executable(name: "Granular", targets: ["Granular"]),
        .executable(name: "granular-cli", targets: ["GranularCLI"]),
        // Linked into the Premiere Pro and After Effects effect by Scripts/build-adobe-effect.sh.
        .library(name: "GranularEffectBridge", type: .static, targets: ["GranularEffectBridge"])
    ],
    dependencies: [
        // The family's shared Mac components.
        .package(url: "https://github.com/dmccullum/DMKit.git", from: "1.1.0")
    ],
    targets: [
        .target(
            name: "GranularCore",
            path: "Sources/GranularCore",
            // CompileFilmKernels builds this into the bundle's metallibs.
            exclude: ["FilmKernels.metal"],
            resources: [
                .copy("FilmStocks")
            ],
            plugins: ["CompileFilmKernels"]
        ),
        .plugin(
            name: "CompileFilmKernels",
            capability: .buildTool(),
            path: "Plugins/CompileFilmKernels"
        ),
        .executableTarget(
            name: "Granular",
            dependencies: [
                "GranularCore",
                .product(name: "DMKit", package: "DMKit", condition: .when(platforms: [.macOS])),
                .product(name: "DMUpdates", package: "DMKit", condition: .when(platforms: [.macOS]))
            ],
            path: "Sources/Granular",
            swiftSettings: [
                .defaultIsolation(MainActor.self),
                .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
                .enableUpcomingFeature("InferIsolatedConformances")
            ]
        ),
        .executableTarget(
            name: "GranularCLI",
            dependencies: ["GranularCore"],
            path: "Sources/GranularCLI"
        ),
        .target(
            name: "GranularEffectAPI",
            path: "Sources/GranularEffectAPI"
        ),
        .target(
            name: "GranularEffectBridge",
            dependencies: ["GranularCore", "GranularEffectAPI"],
            path: "Sources/GranularEffectBridge"
        ),
        .testTarget(
            name: "GranularCoreTests",
            dependencies: ["GranularCore"],
            path: "Tests/GranularCoreTests",
            exclude: ["RenderReferences"]
        )
    ]
)
