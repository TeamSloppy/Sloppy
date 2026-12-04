// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SloppyMessageContent",
    platforms: [.macOS(.v14), .iOS(.v16), .visionOS(.v1)],
    products: [.library(name: "SloppyMessageContent", targets: ["SloppyMessageContent"])],
    targets: [.target(name: "SloppyMessageContent")]
)
