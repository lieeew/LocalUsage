// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "LocalUsage",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "LocalUsageCore", targets: ["LocalUsageCore"]),
        .executable(name: "LocalUsage", targets: ["LocalUsageApp"])
    ],
    targets: [
        .target(
            name: "LocalUsageCore",
            resources: [
                .copy("Resources/pricing_supplement.json"),
                .copy("Resources/pricing_litellm_snapshot.json")
            ],
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .executableTarget(
            name: "LocalUsageApp",
            dependencies: ["LocalUsageCore"]
        ),
        .testTarget(
            name: "LocalUsageCoreTests",
            dependencies: ["LocalUsageCore"]
        )
    ]
)
