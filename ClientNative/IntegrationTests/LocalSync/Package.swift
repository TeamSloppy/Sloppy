// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "LocalSmoke",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(path: "../.."),
        .package(path: "../../../../sloppy_service"),
        .package(path: "../../../Packages/SloppyRemoteProtocol"),
        .package(path: "../../../Packages/SloppyConsoleProtocol"),
        .package(url: "https://github.com/apple/swift-crypto.git", from: "4.0.0"),
    ],
    targets: [
        .testTarget(name: "LocalSmokeTests", dependencies: [
            .product(name: "ConsoleCore", package: "sloppy_service"),
            .product(name: "SloppyClientCore", package: "ClientNative"),
            .product(name: "SloppyLocalAgent", package: "ClientNative"),
            .product(name: "SloppyRemoteProtocol", package: "SloppyRemoteProtocol"),
            .product(name: "SloppyConsoleProtocol", package: "SloppyConsoleProtocol"),
            .product(name: "Crypto", package: "swift-crypto")
        ])
    ]
)
