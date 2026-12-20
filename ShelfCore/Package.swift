// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ShelfCore",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "ShelfCore", targets: ["ShelfCore"]),
        .library(name: "ShelfPlatform", targets: ["ShelfPlatform"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.12.1")
    ],
    targets: [
        .target(
            name: "ShelfCore",
            dependencies: [.product(name: "GRDB", package: "GRDB.swift")],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .target(
            name: "ShelfPlatform",
            dependencies: ["ShelfCore"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "ShelfCoreTests",
            dependencies: ["ShelfCore"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "ShelfPlatformTests",
            dependencies: ["ShelfPlatform"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
