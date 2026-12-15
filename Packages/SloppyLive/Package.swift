// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SloppyLive",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "sloppy-live", targets: ["SloppyLive"])],
    dependencies: [.package(path: "../SloppyComputerControl")],
    targets: [
        .executableTarget(name: "SloppyLive", dependencies: ["SloppyComputerControl"]),
        .testTarget(name: "SloppyLiveTests", dependencies: ["SloppyLive"])
    ]
)
