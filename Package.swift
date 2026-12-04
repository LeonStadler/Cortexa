// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "WisprLocal",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v26),
        .iOS(.v17)
    ],
    products: [
        .library(name: "AIProcessingCore", targets: ["AIProcessingCore"]),
        .library(name: "ASRCore", targets: ["ASRCore"]),
        .library(name: "FluidASRMac", targets: ["FluidASRMac"]),
        .library(name: "AudioCore", targets: ["AudioCore"]),
        .library(name: "SessionCore", targets: ["SessionCore"]),
        .library(name: "JobPersistence", targets: ["JobPersistence"]),
        .library(name: "SnippetCore", targets: ["SnippetCore"]),
        .library(name: "TextTargetMac", targets: ["TextTargetMac"]),
        .library(name: "CapabilityCore", targets: ["CapabilityCore"]),
        .library(name: "DictationOrchestrationCore", targets: ["DictationOrchestrationCore"])
    ],
    dependencies: [.package(url: "https://github.com/FluidInference/FluidAudio", exact: "0.17.7", traits: [])],
    targets: [
        .target(
            name: "AIProcessingCore"
        ),
        .target(
            name: "ASRCore"
        ),
        .target(name: "FluidASRMac", dependencies: ["ASRCore", .product(name: "FluidAudio", package: "FluidAudio", condition: .when(platforms: [.macOS]))]),
        .target(
            name: "AudioCore",
            dependencies: ["ASRCore"]
        ),
        .target(
            name: "SnippetCore"
        ),
        .target(
            name: "SessionCore",
            dependencies: ["SnippetCore"]
        ),
        .target(name: "JobPersistence", dependencies: ["SnippetCore"]),
        .target(
            name: "TextTargetMac"
        ),
        .target(
            name: "CapabilityCore"
        ),
        .target(
            name: "DictationOrchestrationCore",
            dependencies: ["AIProcessingCore", "ASRCore", "AudioCore", "SessionCore", "SnippetCore"]
        ),
        .target(
            name: "AppShellSupport",
            dependencies: [
                "AIProcessingCore",
                "ASRCore",
                "FluidASRMac",
                "AudioCore",
                "CapabilityCore",
                "SessionCore",
                "JobPersistence",
                "SnippetCore",
                "TextTargetMac",
                "DictationOrchestrationCore"
            ],
            path: "apps/macos/AppShell",
            exclude: [
                "WisprLocalMacApp.swift",
                "Resources"
            ]
        ),
        .testTarget(
            name: "AIProcessingCoreTests",
            dependencies: ["AIProcessingCore"]
        ),
        .testTarget(name: "FluidASRMacTests", dependencies: [
            "FluidASRMac", "ASRCore",
            .product(name: "FluidAudio", package: "FluidAudio", condition: .when(platforms: [.macOS]))
        ]),
        .testTarget(
            name: "ASRCoreTests",
            dependencies: ["ASRCore"]
        ),
        .testTarget(
            name: "AudioCoreTests",
            dependencies: ["AudioCore"]
        ),
        .testTarget(
            name: "SnippetCoreTests",
            dependencies: ["SnippetCore"]
        ),
        .testTarget(
            name: "SessionCoreTests",
            dependencies: ["SessionCore"]
        ),
        .testTarget(name: "JobPersistenceTests", dependencies: ["JobPersistence"]),
        .testTarget(name: "TextTargetMacTests", dependencies: ["TextTargetMac"]),
        .testTarget(
            name: "CapabilityCoreTests",
            dependencies: ["CapabilityCore"]
        ),
        .testTarget(
            name: "DictationOrchestrationCoreTests",
            dependencies: [
                "DictationOrchestrationCore", "AIProcessingCore", "ASRCore", "AudioCore", "SessionCore", "SnippetCore"
            ]
        ),
        .testTarget(
            name: "DocsContractTests",
            dependencies: []
        ),
        .testTarget(
            name: "AppShellSupportTests",
            dependencies: [
                "AppShellSupport", "AudioCore", "JobPersistence", "SessionCore",
                "DictationOrchestrationCore"
            ]
        )
    ],
    swiftLanguageModes: [.v5]
)
