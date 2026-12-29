#if canImport(XCTest)
import Foundation
import XCTest

final class DocsContractTests: XCTestCase {
    func testApiDesignDocumentsCurrentDictationOptions() throws {
        let apiDesign = try readRepositoryFile("docs/api-design.md")

        XCTAssertTrue(apiDesign.contains("liveRewriteScope"))
        XCTAssertTrue(apiDesign.contains("finalResultDeliveryMode"))
        XCTAssertTrue(apiDesign.contains("clipboardFallbackWhenNoTarget"))
        XCTAssertTrue(apiDesign.contains("bounded mutable tail"))
    }

    func testSystemDesignDescribesMutableTailAndLiveRewriteScope() throws {
        let systemDesign = try readRepositoryFile("docs/system-design.md")

        XCTAssertTrue(systemDesign.contains("mutable tail"))
        XCTAssertTrue(systemDesign.contains("live rewrite scope"))
    }

    func testManualArchitectureAcceptanceCoversCriticalRuntimeGates() throws {
        let guide = try readRepositoryFile("docs/architecture-manual-acceptance.md")
        let requiredChecks = [
            "Streaming Insert",
            "Audioverarbeitung ist überlastet",
            "Fertigstellen & Beenden",
            "Sichern & Beenden",
            "Weiterarbeiten",
            "TextEdit",
            "Notes",
            "VS Code",
            "Recovery sichtbar",
            "Auto-Send",
            "Letztes Diktat kopieren",
        ]

        for check in requiredChecks {
            XCTAssertTrue(guide.localizedCaseInsensitiveContains(check), "Missing manual acceptance check: \(check)")
        }
    }

    func testUninstallUsesImmediateHandoffAndRegistersQuitShortcut() throws {
        let app = try readRepositoryFile("apps/macos/AppShell/WisprLocalMacApp.swift")
        let menu = try readRepositoryFile("apps/macos/AppShell/MenuBarContentView.swift")
        let uninstall = try readRepositoryFile("apps/macos/AppShell/AppUninstaller.swift")

        XCTAssertTrue(app.contains("AppUninstaller.isTerminationHandoffPending"))
        XCTAssertTrue(menu.contains(".keyboardShortcut(\"q\", modifiers: [.command])"))
        XCTAssertTrue(uninstall.contains("static var isTerminationHandoffPending"))
    }

    func testLicensingAndReadmeMatchDistributionAndUpdateBehavior() throws {
        let licensing = try readRepositoryFile("docs/licensing.md")
        let readme = try readRepositoryFile("README.md")
        let ciWorkflow = try readRepositoryFile(".github/workflows/ci.yml")

        XCTAssertTrue(licensing.contains("Apache License, Version 2.0"))
        XCTAssertTrue(licensing.contains("NOTICE"))
        XCTAssertTrue(licensing.contains("keine lokale Lizenzschlüssel-Aktivierung"))
        XCTAssertFalse(readme.contains("WISPR_LICENSE_PUBLIC_KEY_BASE64"))
        XCTAssertFalse(ciWorkflow.contains("WISPR_LICENSE_PUBLIC_KEY_BASE64"))
        XCTAssertTrue(readme.contains("permanent sichtbarem manuellen Check"))
    }

    func testVersionFileIsSourceForGeneratedProjectVersion() throws {
        let projectConfiguration = try readRepositoryFile("apps/macos/WisprLocalMac/project.yml")
        let projectGenerator = try readRepositoryFile("scripts/generate_macos_xcodeproj.sh")

        XCTAssertTrue(projectConfiguration.contains("MARKETING_VERSION: ${APP_MARKETING_VERSION}"))
        XCTAssertTrue(projectGenerator.contains(#"cat "${ROOT_DIR}/VERSION""#))
    }

    func testMacOSMinimumVersionDocumentationMatchesProjectTarget() throws {
        let projectConfiguration = try readRepositoryFile("apps/macos/WisprLocalMac/project.yml")
        let packageManifest = try readRepositoryFile("Package.swift")
        let macOSReadme = try readRepositoryFile("apps/macos/README.md")

        XCTAssertTrue(projectConfiguration.contains("MACOSX_DEPLOYMENT_TARGET: '26.0'"))
        XCTAssertTrue(packageManifest.contains(".macOS(.v26)"))
        XCTAssertTrue(macOSReadme.contains("the app's minimum supported version is macOS 26"))
        XCTAssertFalse(macOSReadme.contains("macOS 14 minimum"))
    }

    func testDictationCompositionUsesTheASREngineFactoryBoundary() throws {
        let runtime = try readRepositoryFile("apps/macos/AppShell/DictationRuntime.swift")
        let appState = try readRepositoryFile("apps/macos/AppShell/MacAppState.swift")
        let factory = try readRepositoryFile("apps/macos/AppShell/SpeechRecognitionEngineFactory.swift")
        let concreteEngineTypes = ["WhisperCppEngine", "NemoSpeechEngine", "FluidSpeechEngine"]

        for engineType in concreteEngineTypes {
            XCTAssertFalse(runtime.contains(engineType), "DictationRuntime must stay independent of \(engineType).")
            XCTAssertFalse(appState.contains(engineType), "MacAppState must stay independent of \(engineType).")
            XCTAssertTrue(factory.contains(engineType), "The ASR factory must own the \(engineType) adapter mapping.")
        }
    }

    func testMacOSPackagingValidatesBundledRuntimeBeforeArchiveAndSmoke() throws {
        let archiveScript = try readRepositoryFile("scripts/archive_macos_release.sh")
        let dmgScript = try readRepositoryFile("scripts/create_macos_dmg.sh")
        let smokeScript = try readRepositoryFile("scripts/smoke_test_macos_app.sh")
        let runtimeValidationScript = try readRepositoryFile("scripts/validate_macos_app_runtime.sh")

        XCTAssertTrue(archiveScript.contains("validate_macos_app_runtime.sh"))
        XCTAssertTrue(dmgScript.contains("validate_macos_app_runtime.sh"))
        XCTAssertTrue(smokeScript.contains("validate_macos_app_runtime.sh"))
        XCTAssertTrue(runtimeValidationScript.contains("whisper-cli"))
        XCTAssertTrue(runtimeValidationScript.contains("runtime-manifest.json"))
        XCTAssertTrue(runtimeValidationScript.contains("python3 -m json.tool"))
        XCTAssertTrue(runtimeValidationScript.contains("--help"))
    }

    func testReleaseRuntimeIsCopiedOnlyAsFolderResource() throws {
        let project = try readRepositoryFile("apps/macos/WisprLocalMac/project.yml")
        let release = try readRepositoryFile("scripts/build_macos_open_source_release.sh")

        XCTAssertTrue(project.contains("- Resources/Runtime\n"))
        XCTAssertTrue(project.contains("- Resources/Runtime/**\n"))
        XCTAssertTrue(project.contains("- path: ../AppShell/Resources/Runtime\n"))
        XCTAssertTrue(release.contains("The open-source release must not include a speech model."))
    }

    func testDMGBackgroundMatchesFinderWindowCanvas() throws {
        let background = try readRepositoryFile(
            "apps/macos/AppShell/Resources/CortexaInstallerBackground.svg")
        let dmgScript = try readRepositoryFile("scripts/create_macos_dmg.sh")

        XCTAssertTrue(background.contains("width=\"800\" height=\"500\" viewBox=\"0 0 800 500\""))
        let renderer = try readRepositoryFile("scripts/render_macos_dmg_background.swift")
        XCTAssertTrue(dmgScript.contains("render_macos_dmg_background.swift"))
        XCTAssertTrue(dmgScript.contains("installation@2x.png"))
        XCTAssertTrue(renderer.contains("scale: 1"))
        XCTAssertTrue(renderer.contains("scale: 2"))
        let dmgSettings = try readRepositoryFile("scripts/macos_dmg_settings.py")
        XCTAssertTrue(dmgScript.contains("requirements-macos-dmg.txt"))
        XCTAssertTrue(dmgScript.contains("--settings \"${ROOT_DIR}/scripts/macos_dmg_settings.py\""))
        XCTAssertTrue(dmgSettings.contains("background = defines[\"background\"]"))
        XCTAssertTrue(dmgSettings.contains("window_rect = ((120, 120), (800, 500))"))
        XCTAssertFalse(dmgSettings.contains("hide_extensions"))
        XCTAssertTrue(dmgScript.contains("Packaged app signature verified"))
        XCTAssertTrue(dmgSettings.contains("app_path.name: (190, 260)"))
        XCTAssertTrue(dmgSettings.contains("\"Applications\": (610, 260)"))
        XCTAssertTrue(dmgSettings.contains("format = \"UDZO\""))
        XCTAssertFalse(dmgScript.contains("qlmanage"))
    }

    func testMacOSCortexaBrandingAssetsAreWired() throws {
        let project = try readRepositoryFile("apps/macos/WisprLocalMac/project.yml")
        let iconComposer = try readRepositoryFile("apps/macos/AppShell/Resources/Cortexa.icon/icon.json")
        let horizontalLogo = try readRepositoryFile(
            "apps/macos/AppShell/Resources/Assets.xcassets/CortexaLogoHorizontal.imageset/Contents.json")
        let stackedLogo = try readRepositoryFile(
            "apps/macos/AppShell/Resources/Assets.xcassets/CortexaLogoStacked.imageset/Contents.json")

        XCTAssertTrue(project.contains("- path: ../AppShell\n"))
        XCTAssertTrue(project.contains("ASSETCATALOG_COMPILER_APPICON_NAME: Cortexa"))
        XCTAssertTrue(iconComposer.contains("\"fill\" : \"automatic\""))
        XCTAssertTrue(iconComposer.contains("\"translucency\""))
        XCTAssertTrue(iconComposer.contains("\"hidden-specializations\""))
        XCTAssertTrue(iconComposer.contains("Logo 5 Dark.svg"))
        XCTAssertTrue(horizontalLogo.contains("CortexaLogoHorizontal.svg"))
        XCTAssertTrue(stackedLogo.contains("CortexaLogoStacked.svg"))
    }

    private func readRepositoryFile(_ relativePath: String) throws -> String {
        let repositoryRoot = try locateRepositoryRoot()
        let fileURL = repositoryRoot.appendingPathComponent(relativePath)
        return try String(contentsOf: fileURL, encoding: .utf8)
    }

    private func locateRepositoryRoot() throws -> URL {
        var current = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let fileManager = FileManager.default
        while current.path != "/" {
            let docsURL = current.appendingPathComponent("docs")
            let versionURL = current.appendingPathComponent("VERSION")

            if fileManager.fileExists(atPath: docsURL.path),
                fileManager.fileExists(atPath: versionURL.path)
            {
                return current
            }

            current.deleteLastPathComponent()
        }

        throw NSError(
            domain: "DocsContractTests",
            code: 1,
            userInfo: [
                NSLocalizedDescriptionKey: "Unable to locate repository root from test file path."
            ]
        )
    }
}
#endif
