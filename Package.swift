// swift-tools-version: 6.2
import PackageDescription

// Windows uses patched transport dependencies; optional Unix integrations remain on their supported platforms.
#if os(Windows)
let platformDependencies: [Package.Dependency] = [
    .package(path: "Vendor/swift-acp"),
    .package(path: "Vendor/swift-sdk"),
    .package(path: "Vendor/swift-nio"),
]
let platformRuntimeDependencies: [Target.Dependency] = []
#else
let platformDependencies: [Package.Dependency] = [
    .package(url: "https://github.com/TeamSloppy/CodexBar.git", branch: "main"),
    .package(url: "https://github.com/TeamSloppy/swift-acp.git", branch: "main"),
    .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", from: "0.11.0"),
    .package(url: "https://github.com/apple/swift-nio.git", from: "2.74.0"),
    .package(url: "https://github.com/vapor/postgres-nio.git", from: "1.21.0"),
    .package(url: "https://github.com/swift-server/swift-service-lifecycle.git", from: "2.4.1"),
    .package(url: "https://github.com/swift-otel/swift-otel.git", from: "1.0.0", traits: ["OTLPHTTP"]),
]
let platformRuntimeDependencies: [Target.Dependency] = [
    .product(name: "CodexBarCore", package: "CodexBar"),
    .product(name: "OTel", package: "swift-otel"),
    .product(name: "ServiceLifecycle", package: "swift-service-lifecycle"),
]
#endif

#if os(Windows)
let platformRelayProducts: [Product] = []
let platformRelayTargets: [Target] = []
#else
let platformRelayProducts: [Product] = [
    .library(name: "ManagedRelayCore", targets: ["ManagedRelayCore"]),
    .executable(name: "SloppyRelay", targets: ["SloppyRelay"]),
]
let platformRelayTargets: [Target] = [
    .target(
        name: "ManagedRelayCore",
        dependencies: [
            .product(name: "SloppyRemoteProtocol", package: "SloppyRemoteProtocol"),
            .product(name: "PostgresNIO", package: "postgres-nio"),
            .product(name: "Logging", package: "swift-log"),
        ],
        path: "Sources/ManagedRelayCore",
        resources: [.process("schema.sql")]
    ),
    .executableTarget(
        name: "SloppyRelay",
        dependencies: [
            "ManagedRelayCore",
            .product(name: "SloppyRemoteProtocol", package: "SloppyRemoteProtocol"),
            .product(name: "ArgumentParser", package: "swift-argument-parser"),
            .product(name: "Logging", package: "swift-log"),
            .product(name: "NIOCore", package: "swift-nio"),
            .product(name: "NIOPosix", package: "swift-nio"),
            .product(name: "NIOHTTP1", package: "swift-nio"),
            .product(name: "NIOWebSocket", package: "swift-nio"),
            .product(name: "PostgresNIO", package: "postgres-nio"),
        ],
        path: "Sources/SloppyRelay"
    ),
    .testTarget(
        name: "ManagedRelayCoreTests",
        dependencies: [
            "ManagedRelayCore",
            .product(name: "SloppyRemoteProtocol", package: "SloppyRemoteProtocol"),
        ],
        path: "Tests/ManagedRelayCoreTests"
    )
]
#endif

let package = Package(
    name: "Sloppy",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(name: "Protocols", targets: ["Protocols"]),
        .library(name: "PluginSDK", targets: ["PluginSDK"]),
        .library(name: "AgentRuntime", targets: ["AgentRuntime"]),
        .library(name: "SloppyRuntime", targets: ["SloppyRuntime"]),
        .library(name: "SloppySDK", targets: ["SloppySDK"]),
        .library(name: "ChannelPluginSupport", targets: ["ChannelPluginSupport"]),
        .library(name: "ChannelPluginTelegram", targets: ["ChannelPluginTelegram"]),
        .library(name: "ChannelPluginDiscord", targets: ["ChannelPluginDiscord"]),
        .library(name: "SloppyNodeCore", targets: ["SloppyNodeCore"]),
        .executable(name: "sloppy", targets: ["sloppy"]),
        .executable(name: "SloppyNode", targets: ["SloppyNode"]),
    ] + platformRelayProducts,
    dependencies: [
        .package(url: "https://github.com/jpsim/Yams.git", from: "5.4.0"),
        .package(path: "Packages/SloppyA2UI"),
        .package(path: "Packages/SloppyMigration"),
        .package(path: "Packages/SloppyMessageContent"),
        .package(path: "Packages/SloppyRemoteProtocol"),
        .package(path: "Packages/SloppyConsoleProtocol"),
        .package(path: "Packages/SloppyComputerControl"),
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.5.0"),
        .package(url: "https://github.com/apple/swift-configuration.git", from: "0.2.0"),
        .package(url: "https://github.com/apple/swift-log.git", from: "1.6.0"),
        .package(url: "https://github.com/apple/swift-distributed-tracing.git", from: "1.4.1"),
        .package(url: "https://github.com/apple/swift-system.git", from: "1.6.0"),
        .package(url: "https://github.com/apple/swift-metrics.git", from: "2.4.1"),
        .package(url: "https://github.com/apple/swift-crypto.git", from: "4.0.0"),
        .package(path: "Vendor/AnyLanguageModel"),
        .package(path: "Packages/SwiftTiktoken"),
        .package(path: "Packages/TauTUI"),
        .package(url: "https://github.com/swiftlang/swift-tools-protocols.git", branch: "main"),
    ] + platformDependencies,
    targets: [
        .target(
            name: "CSloppyQuickJS",
            exclude: ["LICENSE", "VERSION"],
            cSettings: [.define("_GNU_SOURCE"), .define("CONFIG_VERSION", to: "\"2026-06-04\"")],
            linkerSettings: [.linkedLibrary("m", .when(platforms: [.linux]))]
        ),
        .systemLibrary(name: "CWidgetZlib", pkgConfig: "zlib", providers: [.apt(["zlib1g-dev"]), .brew(["zlib"])]),
        .target(
            name: "Protocols",
            dependencies: [
                .product(name: "SloppyA2UI", package: "SloppyA2UI"),
                .product(name: "SloppyComputerControl", package: "SloppyComputerControl"),
                .product(name: "Logging", package: "swift-log"),
            ],
            path: "Sources/Protocols"
        ),
        .target(
            name: "PluginSDK",
            dependencies: [
                .product(name: "SwiftTiktoken", package: "SwiftTiktoken"),
                "Protocols",
                .product(name: "AnyLanguageModel", package: "AnyLanguageModel"),
                .product(name: "Logging", package: "swift-log"),
            ],
            path: "Sources/PluginSDK",
            resources: [.copy("Resources/Tokenizers")]
        ),
        .target(
            name: "ChannelPluginSupport",
            path: "Sources/ChannelPluginSupport"
        ),
        .target(
            name: "AgentRuntime",
            dependencies: [
                .product(name: "Metrics", package: "swift-metrics"),
                "Protocols",
                "PluginSDK",
                .product(name: "Logging", package: "swift-log"),
            ],
            path: "Sources/AgentRuntime"
        ),
        .target(
            name: "SloppyRuntime",
            dependencies: [
                .product(name: "SloppyMessageContent", package: "SloppyMessageContent"),
                "AgentRuntime",
                "PluginSDK",
                "Protocols",
                .product(name: "AnyLanguageModel", package: "AnyLanguageModel"),
            ],
            path: "Sources/SloppyRuntime",
            resources: [.copy("Resources/Prompts")]
        ),
        .target(
            name: "SloppySDK",
            dependencies: [
                "Protocols"
            ],
            path: "Sources/SloppySDK"
        ),
        .executableTarget(
            name: "sloppy",
            dependencies: [
                .target(name: "CSloppyQuickJS", condition: .when(platforms: [.macOS, .linux])),
                .product(name: "SloppyConsoleProtocol", package: "SloppyConsoleProtocol"),
                .product(name: "SloppyMessageContent", package: "SloppyMessageContent"),
                .product(name: "SloppyRemoteProtocol", package: "SloppyRemoteProtocol"),
                .product(name: "SloppyMigration", package: "SloppyMigration"),
                "AgentRuntime",
                "SloppyRuntime",
                "ChannelPluginSupport",
                "ChannelPluginDiscord",
                "ChannelPluginTelegram",
                "Protocols",
                "PluginSDK",
                "SloppyNodeCLI",
                "SloppyNodeCore",
                "CSQLite3",
                .product(name: "SloppyComputerControl", package: "SloppyComputerControl"),
                .product(name: "AnyLanguageModel", package: "AnyLanguageModel"),
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
                .product(name: "Configuration", package: "swift-configuration"),
                .product(name: "Logging", package: "swift-log"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
                .product(name: "NIOWebSocket", package: "swift-nio"),
                .product(name: "Tracing", package: "swift-distributed-tracing"),
                .product(name: "Metrics", package: "swift-metrics"),
                .product(name: "TauTUI", package: "TauTUI"),
                .product(name: "MCP", package: "swift-sdk"),
                .product(name: "Yams", package: "Yams"),
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "CryptoExtras", package: "swift-crypto"),
                .product(name: "ACP", package: "swift-acp"),
                .product(name: "ACPModel", package: "swift-acp"),
                .product(name: "ACPHTTP", package: "swift-acp"),
                .product(name: "SystemPackage", package: "swift-system"),
                .product(name: "LanguageServerProtocol", package: "swift-tools-protocols"),
                .product(name: "LanguageServerProtocolTransport", package: "swift-tools-protocols"),
            ] + platformRuntimeDependencies,
            path: "Sources/sloppy",
            resources: [
                .copy("Resources/Skills"),
                .copy("Resources/Windows"),
                .process("Resources/sloppy-version.json"),
                .copy("Resources/CodeModeBridge.js"),
                .process("Storage/schema.sql"),
            ]
        ),
        .executableTarget(
            name: "SloppyNode",
            dependencies: [
                "SloppyNodeCLI",
            ],
            path: "Sources/Node"
        ),
        .target(
            name: "SloppyNodeCLI",
            dependencies: [
                "SloppyNodeCore",
                "Protocols",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
                .product(name: "Logging", package: "swift-log"),
            ],
            path: "Sources/SloppyNodeCLI"
        ),
        .target(
            name: "SloppyNodeCore",
            dependencies: [
                "Protocols",
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "SloppyComputerControl", package: "SloppyComputerControl"),
            ],
            path: "Sources/NodeCore"
        ),
        .target(
            name: "ChannelPluginTelegram",
            dependencies: [
                .target(name: "CWidgetZlib", condition: .when(platforms: [.macOS, .linux])),
                "ChannelPluginSupport",
                "Protocols",
                "PluginSDK",
                .product(name: "Logging", package: "swift-log"),
            ],
            path: "Sources/ChannelPluginTelegram"
        ),
        .target(
            name: "ChannelPluginDiscord",
            dependencies: [
                "ChannelPluginSupport",
                "Protocols",
                "PluginSDK",
                .product(name: "Logging", package: "swift-log"),
            ],
            path: "Sources/ChannelPluginDiscord"
        ),
        .testTarget(
            name: "SloppyA2UIContractTests",
            dependencies: [.product(name: "SloppyA2UI", package: "SloppyA2UI")],
            path: "Packages/SloppyA2UI/Tests/SloppyA2UITests",
            resources: [.copy("Fixtures")]
        ),
        .testTarget(
            name: "ProtocolsTests",
            dependencies: ["Protocols"],
            path: "Tests/ProtocolsTests"
        ),
        .testTarget(
            name: "PluginSDKTests",
            dependencies: ["PluginSDK", "Protocols"],
            path: "Tests/PluginSDKTests"
        ),
        .testTarget(
            name: "AgentRuntimeTests",
            dependencies: ["AgentRuntime", "Protocols", "PluginSDK"],
            path: "Tests/AgentRuntimeTests"
        ),
        .testTarget(
            name: "SloppySDKTests",
            dependencies: ["SloppySDK", "Protocols"],
            path: "Tests/SloppySDKTests"
        ),
        .testTarget(
            name: "sloppyTests",
            dependencies: [
                "sloppy",
                .product(name: "SloppyMessageContent", package: "SloppyMessageContent"),
                .product(name: "CryptoExtras", package: "swift-crypto"),
                "AgentRuntime",
                "SloppyRuntime",
                "ChannelPluginDiscord",
                "ChannelPluginTelegram",
                "ChannelPluginSupport",
                "Protocols",
                "PluginSDK",
                "CSQLite3",
            ],
            path: "Tests/sloppyTests"
        ),
        .testTarget(
            name: "SloppyNodeCoreTests",
            dependencies: [
                "SloppyNodeCore",
                "Protocols",
            ],
            path: "Tests/SloppyNodeCoreTests"
        ),
        .target(
            name: "CSQLite3",
            path: "Sources/CSQLite3",
            linkerSettings: [
                .linkedLibrary("winsqlite3", .when(platforms: [.windows])),
                .linkedLibrary("sqlite3", .when(platforms: [.macOS, .linux])),
            ]
        ),
    ] + platformRelayTargets
)
