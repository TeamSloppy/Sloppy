// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SloppyElectronBridge",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(path: "../../../Packages/SloppyConsoleProtocol"),
        .package(path: "../../../Packages/SloppyRemoteProtocol"),
        .package(url: "https://github.com/apple/swift-crypto.git", from: "4.0.0")
    ],
    targets: [
        .executableTarget(
            name: "SloppyElectronBridge",
            dependencies: [
                "SloppyConsoleProtocol",
                "SloppyRemoteProtocol",
                .product(name: "Crypto", package: "swift-crypto")
            ]
        ),
        .testTarget(
            name: "SloppyElectronBridgeTests",
            dependencies: [
                "SloppyElectronBridge",
                "SloppyConsoleProtocol",
                "SloppyRemoteProtocol",
                .product(name: "Crypto", package: "swift-crypto")
            ]
        )
    ]
)
