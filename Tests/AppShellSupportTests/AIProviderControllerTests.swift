#if canImport(XCTest)
import AIProcessingCore
import Foundation
import XCTest
@testable import AppShellSupport

@MainActor
final class AIProviderControllerTests: XCTestCase {
    func testSelectedRemoteProviderChangeClearsDraftWithoutLoadingStoredAPIKey() {
        let state = AIProviderControllerState()
        let secretStore = AppShellTestSecretStore()
        let provider = AIRemoteProviderConfiguration.template(for: .openAI)
        state.remoteProviders = [provider]
        state.selectedRemoteProviderID = provider.id
        secretStore.keys[provider.id] = "stored-key"

        let controller = makeController(state: state, secretStore: secretStore)
        controller.setRemoteProviderAPIKeyDraft("stale draft")

        controller.selectRemoteProvider(id: provider.id)

        XCTAssertEqual(controller.remoteProviderAPIKeyDraft, "")
        XCTAssertEqual(state.selectedRemoteProviderID, provider.id)
        XCTAssertEqual(state.persistSelectedRemoteProviderIDCallCount, 1)
        XCTAssertTrue(secretStore.loadCalls.isEmpty)
    }

    func testAddRemoteProviderSelectsNewProviderAndKeepsItDisabled() {
        let state = AIProviderControllerState()
        let controller = makeController(state: state)

        controller.addRemoteProvider(preset: .customOpenAICompatible)

        XCTAssertEqual(state.remoteProviders.count, 1)
        XCTAssertEqual(state.selectedRemoteProviderID, state.remoteProviders.first?.id)
        XCTAssertFalse(state.remoteProviders[0].isEnabled)
        XCTAssertEqual(state.remoteProviders[0].displayName, "Custom API")
    }

    func testSaveSelectedRemoteProviderAPIKeyTrimsAndClearsValues() {
        let state = AIProviderControllerState()
        let secretStore = AppShellTestSecretStore()
        let provider = AIRemoteProviderConfiguration.template(for: .openAI)
        state.remoteProviders = [provider]
        state.selectedRemoteProviderID = provider.id

        let controller = makeController(state: state, secretStore: secretStore)

        controller.setRemoteProviderAPIKeyDraft("  fresh-key  ")
        controller.saveSelectedRemoteProviderAPIKey()
        XCTAssertEqual(secretStore.keys[provider.id], "fresh-key")
        XCTAssertEqual(controller.remoteProviderAPIKeyDraft, "")
        XCTAssertEqual(secretStore.saveCalls.last?.providerID, provider.id)

        controller.setRemoteProviderAPIKeyDraft("")
        controller.saveSelectedRemoteProviderAPIKey()
        XCTAssertEqual(secretStore.keys[provider.id], "fresh-key")
        XCTAssertTrue(secretStore.removeCalls.isEmpty)

        controller.setRemoteProviderAPIKeyDraft("discard on remove")
        controller.removeSelectedRemoteProviderAPIKey()
        XCTAssertNil(secretStore.keys[provider.id])
        XCTAssertEqual(controller.remoteProviderAPIKeyDraft, "")
        XCTAssertEqual(secretStore.removeCalls.last, provider.id)
    }

    func testFailedAPIKeySaveRetainsDraftAndStoredKey() {
        let state = AIProviderControllerState()
        let secretStore = AppShellTestSecretStore()
        let provider = AIRemoteProviderConfiguration.template(for: .openAI)
        state.remoteProviders = [provider]
        state.selectedRemoteProviderID = provider.id
        secretStore.keys[provider.id] = "stored-key"
        secretStore.saveError = NSError(domain: "AIProviderControllerTests", code: 1)

        let controller = makeController(state: state, secretStore: secretStore)
        controller.setRemoteProviderAPIKeyDraft("fresh-key")

        controller.saveSelectedRemoteProviderAPIKey()

        XCTAssertEqual(controller.remoteProviderAPIKeyDraft, "fresh-key")
        XCTAssertEqual(secretStore.keys[provider.id], "stored-key")
        XCTAssertTrue(secretStore.saveCalls.isEmpty)
        XCTAssertTrue(state.diagnostics.last?.contains("konnte nicht gespeichert") == true)
    }

    func testRemoveSelectedRemoteProviderClearsSelectionAndKey() {
        let state = AIProviderControllerState()
        let secretStore = AppShellTestSecretStore()
        let first = AIRemoteProviderConfiguration.template(for: .openAI)
        let second = AIRemoteProviderConfiguration.template(for: .ollama)
        state.remoteProviders = [first, second]
        state.selectedRemoteProviderID = first.id
        secretStore.keys[first.id] = "stored-key"

        let runtime = AppShellTestDictationRuntime()
        let controller = makeController(state: state, secretStore: secretStore, runtime: runtime)

        controller.removeSelectedRemoteProvider()

        XCTAssertEqual(state.remoteProviders.map(\.id), [second.id])
        XCTAssertEqual(state.selectedRemoteProviderID, second.id)
        XCTAssertEqual(secretStore.removeCalls, [first.id])
        XCTAssertEqual(state.persistCallCount, 1)
        XCTAssertEqual(state.persistSelectedRemoteProviderIDCallCount, 1)
        XCTAssertEqual(runtime.aiProcessingServiceCount, 1)
    }

    func testRemoteProviderEditRebuildsAIStackOnce() {
        let state = AIProviderControllerState()
        let runtime = AppShellTestDictationRuntime()
        let controller = makeController(state: state, runtime: runtime)

        controller.addRemoteProvider(preset: .customOpenAICompatible)
        XCTAssertEqual(runtime.aiProcessingServiceCount, 1)
        XCTAssertEqual(state.persistCallCount, 1)

        controller.updateSelectedRemoteProvider { $0.displayName = "Updated" }
        XCTAssertEqual(runtime.aiProcessingServiceCount, 2)
        XCTAssertEqual(state.persistCallCount, 2)
        XCTAssertEqual(state.persistSelectedRemoteProviderIDCallCount, 1)
    }

    func testSelectedAIModelRefreshFallsBackWhenSelectionNoLongerExists() {
        let state = AIProviderControllerState()
        let controller = makeController(state: state)

        state.selectedAIModelID = "missing-model"

        controller.selectedAIModelDidChange()

        XCTAssertFalse(controller.aiModels.isEmpty)
        XCTAssertNotEqual(state.selectedAIModelID, "missing-model")
        XCTAssertTrue(controller.aiModels.contains(where: { $0.id == state.selectedAIModelID }))
    }

    func testFallbackSelectionDoesNotRebuildTheAIStackTwice() {
        let state = AIProviderControllerState()
        let runtime = AppShellTestDictationRuntime()
        var controller: AIProviderController?
        controller = makeController(
            state: state,
            secretStore: AppShellTestSecretStore(),
            runtime: runtime,
            onSelectedAIModelIDChange: {
                controller?.selectedAIModelDidChange()
            })

        controller?.rebuildAIProcessingStack(reason: "initial-load")

        XCTAssertNotNil(state.selectedAIModelID)
        XCTAssertEqual(runtime.aiProcessingServiceCount, 1)
    }

    func testSelectedAIModelRefreshKeepsExistingSelectionWhenItIsStillAvailable() {
        let state = AIProviderControllerState()
        let controller = makeController(state: state)

        controller.selectedAIModelDidChange()

        let initialSelection = state.selectedAIModelID
        XCTAssertNotNil(initialSelection)

        controller.selectedAIModelDidChange()

        XCTAssertEqual(state.selectedAIModelID, initialSelection)
        XCTAssertTrue(controller.aiModels.contains(where: { $0.id == state.selectedAIModelID }))
    }

    func testRemoteProviderCatalogStillRequiresAStoredKeyWithoutLoadingItsValue() {
        let state = AIProviderControllerState()
        var provider = AIRemoteProviderConfiguration.template(for: .openAI)
        provider.isEnabled = true
        provider.discoveredModels = [AIRemoteModel(id: "gpt-test", displayName: "Test model")]
        state.remoteProviders = [provider]
        let secretStore = AppShellTestSecretStore()
        let controller = makeController(state: state, secretStore: secretStore)

        controller.selectedAIModelDidChange()

        XCTAssertFalse(controller.aiModels.contains(where: { $0.providerID == provider.id }))
        XCTAssertTrue(secretStore.loadCalls.isEmpty)

        secretStore.keys[provider.id] = "stored-key"
        controller.selectedAIModelDidChange()

        XCTAssertTrue(controller.aiModels.contains(where: { $0.providerID == provider.id }))
        XCTAssertTrue(secretStore.loadCalls.isEmpty)
    }

    private func makeController(
        state: AIProviderControllerState,
        secretStore: AppShellTestSecretStore = AppShellTestSecretStore(),
        runtime: AppShellTestDictationRuntime = AppShellTestDictationRuntime()
    ) -> AIProviderController {
        makeController(
            state: state,
            secretStore: secretStore,
            runtime: runtime,
            onSelectedAIModelIDChange: {})
    }

    private func makeController(
        state: AIProviderControllerState,
        secretStore: AppShellTestSecretStore,
        runtime: AppShellTestDictationRuntime,
        onSelectedAIModelIDChange: @escaping () -> Void
    ) -> AIProviderController {
        AIProviderController(
            aiRemoteProviderSecretStore: secretStore,
            dictationRuntime: runtime,
            remoteProviders: state.remoteProviders,
            selectedRemoteProviderID: state.selectedRemoteProviderID,
            currentSelectedAIModelID: { state.selectedAIModelID },
            setSelectedAIModelID: {
                state.selectedAIModelID = $0
                onSelectedAIModelIDChange()
            },
            currentAIProcessingEnabled: { state.aiProcessingEnabled },
            setAIProcessingEnabled: { state.aiProcessingEnabled = $0 },
            persistRemoteProviders: {
                state.remoteProviders = $0
                state.persistCallCount += 1
            },
            persistSelectedRemoteProviderID: {
                state.selectedRemoteProviderID = $0
                state.persistSelectedRemoteProviderIDCallCount += 1
            },
            appendDiagnostic: { state.diagnostics.append($0) },
            appendAudit: { state.auditLines.append($0) }
        )
    }
}

private final class AIProviderControllerState {
    var remoteProviders: [AIRemoteProviderConfiguration] = []
    var selectedRemoteProviderID: String?
    var selectedAIModelID: String?
    var aiProcessingEnabled = false
    var persistCallCount = 0
    var persistSelectedRemoteProviderIDCallCount = 0
    var diagnostics: [String] = []
    var auditLines: [String] = []
}
#endif
