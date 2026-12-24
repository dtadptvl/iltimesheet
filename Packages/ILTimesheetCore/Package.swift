// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ILTimesheetCore",
    defaultLocalization: "vi",
    platforms: [
        .iOS(.v17),
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "ILTimesheetCore",
            targets: ["ILTimesheetCore"]
        )
    ],
    targets: [
        .target(
            name: "ILTimesheetCore",
            linkerSettings: [
                .linkedLibrary("z")
            ]
        ),
        .testTarget(
            name: "ILTimesheetCoreTests",
            dependencies: ["ILTimesheetCore"]
        )
    ]
)
