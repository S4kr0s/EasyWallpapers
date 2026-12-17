// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "EasyWallpapers",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "EasyWallpapersCore", targets: ["EasyWallpapersCore"]),
        .executable(name: "EasyWallpapers", targets: ["EasyWallpapers"]),
        .executable(name: "EasyWallpapersCLI", targets: ["EasyWallpapersCLI"]),
    ],
    dependencies: [
        .package(url: "https://github.com/S4kr0s/EasyKit.git", from: "1.0.0"),
    ],
    targets: [
        .target(
            name: "EasyWallpapersCore",
            path: "Sources/EasyWallpapersCore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "EasyWallpapers",
            dependencies: [
                "EasyWallpapersCore",
                .product(name: "EasyKit", package: "EasyKit"),
                .product(name: "EasyUpdater", package: "EasyKit"),
            ],
            path: "Sources/EasyWallpapers",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Metal"),
                .linkedFramework("MetalKit"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("WebKit"),
                .linkedFramework("IOKit"),
                .linkedFramework("ServiceManagement"),
            ]
        ),
        .executableTarget(
            name: "EasyWallpapersCLI",
            dependencies: ["EasyWallpapersCore"],
            path: "Sources/EasyWallpapersCLI",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Metal"),
            ]
        ),
        .testTarget(
            name: "EasyWallpapersTests",
            dependencies: ["EasyWallpapersCore", "EasyWallpapers", "EasyWallpapersCLI", "EasyKit"],
            path: "Tests/EasyWallpapersTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
