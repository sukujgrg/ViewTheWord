// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ViewTheWordCore",
    platforms: [.macOS("26.0")],
    products: [.library(name: "ViewTheWordCore", targets: ["ViewTheWordCore"])],
    targets: [
        .target(name: "ViewTheWordCore", path: "ViewTheWord", exclude: [
            "ViewTheWordApp.swift", "SparkleUpdateDriver.swift", "Resources", "Preview Content", "Info.plist",
            "ViewTheWord.entitlements", "ViewTheWordRelease.entitlements",
            // Mach bridge C/header belong to the app/helper Xcode targets only.
            "Output/Network/IPC/NetworkMachBridge.c",
            "Output/Network/IPC/NetworkMachBridge.h",
            "Output/Network/IPC/NetworkHelperSupervisor.swift",
            "Output/Network/IPC/NetworkMachMailbox.swift",
            "Output/Network/Diagnostics"
        ]),
        .testTarget(name: "ViewTheWordCoreTests", dependencies: ["ViewTheWordCore"], path: "Tests")
    ]
)
