// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "IntuosProDriver",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "IntuosProCore", targets: ["IntuosProCore"]),
        .executable(name: "IntuosProDriver", targets: ["IntuosProDriver"])
    ],
    targets: [
        .target(
            name: "IntuosProCore",
            path: "Sources/IntuosProDriver",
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
            name: "IntuosProDriver",
            dependencies: ["IntuosProCore"],
            path: "Sources/IntuosProApp"
        ),
        .testTarget(
            name: "IntuosProDriverTests",
            dependencies: ["IntuosProCore"],
            path: "Tests/IntuosProDriverTests"
        )
    ]
)
