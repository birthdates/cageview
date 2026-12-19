// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "cageview",
    platforms: [
        .macOS(.v13),
    ],
    products: [
        .library(name: "CageViewCore", targets: ["CageViewCore"]),
        .executable(name: "cageview", targets: ["cageview"]),
    ],
    dependencies: [],
    targets: [
        .target(
            name: "CageViewCore",
            dependencies: [],
            swiftSettings: [
                .unsafeFlags(["-warnings-as-errors"], .when(configuration: .release)),
            ]
        ),
        .executableTarget(
            name: "cageview",
            dependencies: ["CageViewCore"]
        ),
        .testTarget(
            name: "CageViewTests",
            dependencies: ["CageViewCore"]
        ),
    ]
)
