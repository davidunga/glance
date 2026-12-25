// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "vu",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "vu", targets: ["vu"]),
    ],
    dependencies: [
        // A reviewed revision, not a branch, so a build can't change by itself.
        .package(url: "https://github.com/apple/swift-markdown.git",
                 revision: "55d66d9a9e8d4fd3f48d111b0d437e82fe451903"),
    ],
    targets: [
        .executableTarget(
            name: "vu",
            dependencies: [
                .product(name: "Markdown", package: "swift-markdown"),
            ],
            path: "Sources/glance",
            // Highlight.js assets are copied straight into Contents/Resources/
            // by build.sh and loaded via Bundle.main at runtime — see PageShell.swift.
            exclude: [
                "Resources",
            ]
        ),
        .testTarget(
            name: "ViewerTests",
            dependencies: ["vu"]
        ),
    ]
)
