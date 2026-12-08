// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OpenNib",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "OpenNibCore", targets: ["OpenNibCore"]),
        .executable(name: "OpenNib", targets: ["OpenNib"])
    ],
    targets: [
        .target(
            name: "OpenNibCore",
            path: "Sources/OpenNibCore",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("Carbon")
            ]
        ),
        .executableTarget(
            name: "OpenNib",
            dependencies: ["OpenNibCore"],
            path: "Sources/OpenNibApp"
        ),
        .testTarget(
            name: "OpenNibTests",
            dependencies: ["OpenNibCore"],
            path: "Tests/OpenNibTests"
        )
    ]
)
