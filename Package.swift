// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "VideoEngine",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "EngineCore", targets: ["EngineCore"]),
        .executable(name: "video-engine", targets: ["StudioCLI"]),
        .executable(name: "VideoStudio", targets: ["StudioApp"]),
        .executable(name: "video-engine-check", targets: ["StudioQualification"]),
    ],
    targets: [
        .systemLibrary(name: "CSQLite", pkgConfig: "sqlite3"),
        .target(name: "EngineCore", dependencies: ["CSQLite"]),
        .executableTarget(name: "StudioCLI", dependencies: ["EngineCore"]),
        .executableTarget(name: "StudioApp", dependencies: ["EngineCore"]),
        .executableTarget(name: "StudioQualification", dependencies: ["EngineCore"]),
    ]
)
