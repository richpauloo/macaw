// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "macaw",
    // cohere-metal's library builds for macOS 15; its engine runs on macOS 26+.
    // Before that, Macaw uses the Python fallback engine (Resources/macaw-engine.py).
    platforms: [.macOS("15.0")],
    products: [
        .executable(name: "macaw", targets: ["macaw"]),
    ],
    dependencies: [
        // Cohere Transcribe 2.0 Nano on Metal. Pinned to one reviewed commit (MIT; the
        // weights are Apache-2.0). Unofficial, single-author: review before moving the pin.
        .package(url: "https://github.com/BradleyFarquharson/cohere-metal",
                 revision: "3ff826a9d4ffd43a42632aed550627dab60c6408"),
    ],
    targets: [
        // Pure logic with no AppKit dependency, so it can be unit tested.
        .target(name: "DictateCore", path: "Sources/DictateCore"),
        .executableTarget(
            name: "macaw",
            dependencies: [
                "DictateCore",
                .product(name: "CohereMetal", package: "cohere-metal"),
            ],
            path: "Sources/macaw",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("Carbon"),
                .linkedFramework("Metal"),
            ]
        ),
        .testTarget(
            name: "DictateCoreTests",
            dependencies: ["DictateCore"],
            path: "Tests/DictateCoreTests"
        ),
    ]
)
