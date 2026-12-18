#if canImport(XCTest)
import AVFoundation
import AIProcessingCore
import ASRCore
import AudioCore
import Combine
import Foundation
import XCTest
@testable import AppShellSupport

@MainActor
final class AppShellCharacterizationTests: XCTestCase {
    func testPermissionStatusMappingMatchesSystemStates() {
        XCTAssertEqual(PermissionStatus.microphone(from: .authorized), .granted)
        XCTAssertEqual(PermissionStatus.microphone(from: .denied), .denied)
        XCTAssertEqual(PermissionStatus.microphone(from: .notDetermined), .notDetermined)
        XCTAssertEqual(PermissionStatus.microphone(from: .restricted), .restricted)
        XCTAssertEqual(PermissionStatus.accessibility(isTrusted: true), .granted)
        XCTAssertEqual(PermissionStatus.accessibility(isTrusted: false), .denied)
    }

    func testPermissionRefreshReflectsAccessibilityDenial() async throws {
        let permissions = StubPermissionController(
            microphone: .granted,
            accessibility: .granted
        )
        let state = makeState(permissionController: permissions)
        await state.waitForStartup()

        XCTAssertEqual(state.accessibilityPermissionStatus, .granted)

        let permissionUpdate = expectation(description: "MacAppState forwards coordinator publication")
        permissionUpdate.assertForOverFulfill = false
        let observation = state.objectWillChange.sink { _ in permissionUpdate.fulfill() }

        permissions.accessibilityStatusValue = .denied
        state.refreshPermissionStates()

        XCTAssertEqual(state.accessibilityPermissionStatus, .denied)
        await fulfillment(of: [permissionUpdate], timeout: 1)
        withExtendedLifetime(observation) {}
    }

    func testStartupMaintenanceFailureDoesNotSkipLaterStepsAndProjectsDiagnostics() async {
        let runtime = StubDictationRuntime()
        runtime.pendingDeletionCleanupError = NSError(
            domain: "startup-test",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "pending deletion cleanup failed"])
        runtime.orphanedAudioCount = 2
        runtime.interruptedJobIDs = [UUID()]

        let state = makeState(runtime: runtime)
        await state.waitForStartup()

        XCTAssertEqual(
            runtime.startupMaintenanceOrder,
            ["pending-deletions", "orphaned-audio", "retention", "interrupted-jobs"])
        XCTAssertEqual(runtime.appliedAudioRetentionPolicy, .immediately)
        XCTAssertTrue(state.diagnosticsText.contains("pending deletion cleanup failed"))
        XCTAssertTrue(state.diagnosticsText.contains("2 verwaiste Audioartefakte wurden beim Start entfernt."))
        XCTAssertTrue(state.diagnosticsText.contains("1 unterbrochene Diktate sind für eine manuelle Wiederaufnahme gesichert."))
    }

    func testDiagnosticsControllerPublicationInvalidatesMacAppStateObservers() async {
        let state = makeState()
        XCTAssertFalse(state.diagnosticsText.isEmpty)

        let diagnosticsUpdate = expectation(description: "MacAppState forwards diagnostics publication")
        diagnosticsUpdate.assertForOverFulfill = false
        let observation = state.objectWillChange.sink { _ in diagnosticsUpdate.fulfill() }

        state.appendDiagnostic("forwarded diagnostic")

        await fulfillment(of: [diagnosticsUpdate], timeout: 1)
        XCTAssertTrue(state.diagnosticsText.contains("forwarded diagnostic"))
        withExtendedLifetime(observation) {}
    }

    func testVoiceSelectionMutationInvalidatesPendingPromptRevision() {
        let state = makeState()
        let mutations: [(String, () -> Void)] = [
            ("language", { state.selectedLanguage = .english }),
            ("provider", { state.selectedVoiceProviderID = "changed-provider" }),
            ("model", { state.selectedVoiceModelID = "changed-model" }),
            ("overrides", {
                state.voiceLanguageOverrides = [
                    VoiceLanguageOverride(languageCode: "en", modelID: "changed-model")
                ]
            })
        ]

        for (selection, mutate) in mutations {
            let revision = state.voiceSelectionRevision
            XCTAssertTrue(state.isVoiceSelectionRevisionCurrent(revision), "\(selection) begins current")

            mutate()

            XCTAssertFalse(
                state.isVoiceSelectionRevisionCurrent(revision),
                "\(selection) changes invalidate an in-flight prompt response")
        }
    }

    func testReassigningTheSameVoiceSelectionDoesNotInvalidatePendingPromptRevision() {
        let state = makeState()
        let revision = state.voiceSelectionRevision

        state.selectedLanguage = state.selectedLanguage
        state.selectedVoiceProviderID = state.selectedVoiceProviderID
        state.selectedVoiceModelID = state.selectedVoiceModelID
        state.voiceLanguageOverrides = state.voiceLanguageOverrides

        XCTAssertTrue(state.isVoiceSelectionRevisionCurrent(revision))
    }

    func testAIProcessingSettingsProjectToUIAndBuildImmutableConfiguration() async {
        let state = makeState()
        let settingsUpdate = expectation(description: "AI settings controller forwards publication")
        settingsUpdate.assertForOverFulfill = false
        let observation = state.objectWillChange.sink { _ in settingsUpdate.fulfill() }

        state.aiProcessingEnabled = true
        state.aiProcessingApplyDuringLiveInsertion = true
        state.aiProcessingApplyToFinalResult = false
        state.aiTaskFormatEnabled = true
        state.aiFormattingMode = .documentation
        state.aiCleanupIntensity = 1.5
        state.liveRewriteScope = .currentParagraph

        XCTAssertTrue(state.aiProcessingEnabled)
        XCTAssertTrue(state.aiTaskFormatEnabled)
        XCTAssertTrue(state.aiShowsModeControls)
        XCTAssertFalse(state.aiFormattingModeSupportsSalutation)
        XCTAssertEqual(state.aiRevisionGoal, .adaptFormat)
        XCTAssertEqual(state.aiCleanupIntensity, 1)
        XCTAssertEqual(state.liveRewriteScope, .currentParagraph)

        let configuration = state.aiProcessingConfiguration
        XCTAssertEqual(configuration.selectedModelID, state.selectedAIModelID)
        XCTAssertTrue(configuration.applyDuringLiveInsertion)
        XCTAssertFalse(configuration.applyToFinalResult)
        XCTAssertEqual(configuration.revisionGoal, .adaptFormat)
        XCTAssertEqual(configuration.formattingMode, .documentation)
        XCTAssertEqual(configuration.cleanupIntensity, 1)
        XCTAssertEqual(configuration.formatAdaptationEnabled, true)
        XCTAssertEqual(configuration.salutation, .none)

        await fulfillment(of: [settingsUpdate], timeout: 1)
        withExtendedLifetime(observation) {}
    }

    func testAIContextSettingsInvalidateStateBeforeStartupCompletes() async {
        let runtime = StubDictationRuntime()
        let startupGate = DispatchSemaphore(value: 0)
        runtime.startupMaintenanceGate = startupGate
        let state = makeState(runtime: runtime)
        defer { startupGate.signal() }

        let reachedStartupGate = await eventually { runtime.hasReachedStartupMaintenanceGate }
        XCTAssertTrue(reachedStartupGate)

        let stateUpdate = expectation(description: "AI context setting invalidates MacAppState")
        stateUpdate.assertForOverFulfill = false
        let observation = state.objectWillChange.sink { _ in stateUpdate.fulfill() }

        state.contextAwarenessMode = .off

        await fulfillment(of: [stateUpdate], timeout: 1)
        XCTAssertEqual(state.contextAwarenessMode, .off)
        XCTAssertTrue(runtime.hasReachedStartupMaintenanceGate)
        withExtendedLifetime(observation) {}
        startupGate.signal()
        await state.waitForStartup()
    }

    func testDictationModeSettingsProjectToUIAndNotifyChanges() async {
        let state = makeState()
        var observedChanges = 0
        let observation = state.objectWillChange.sink { _ in observedChanges += 1 }
        defer { observation.cancel() }

        state.streamingEnabled = false
        state.translationOutputMode = .english
        state.performanceProfile = .fast
        state.autoResolveVoiceModelConflicts = true

        XCTAssertFalse(state.streamingEnabled)
        XCTAssertEqual(state.translationOutputMode, .english)
        XCTAssertEqual(state.performanceProfile, .fast)
        XCTAssertTrue(state.autoResolveVoiceModelConflicts)
        let projectedChange = await eventually { observedChanges > 0 }
        XCTAssertTrue(projectedChange)
    }

    func testRecoveryProjectionAndReprocessingUseSeparatePorts() async {
        let runtime = StubDictationRuntime()
        let jobs = AppShellTestDictationJobPersistence()
        let reprocessor = AppShellTestDictationReprocessor()
        let dictation = RecoverableDictationSummary(
            id: UUID(),
            createdAt: Date(timeIntervalSince1970: 1),
            state: .interrupted,
            modelID: "whisper.standard",
            languageCode: "de",
            confirmedSampleCount: 0,
            hasConfirmedAudio: false,
            canReprocessAudio: false,
            canResumeTextProcessing: false,
            canReprocessText: true,
            audioReprocessingUnavailableReason: nil,
            failureMessage: nil
        )
        jobs.recoverableDictations = [dictation]
        let state = makeState(runtime: runtime, jobs: jobs, reprocessor: reprocessor)
        await state.waitForStartup()

        XCTAssertEqual(state.recoverableDictations.map(\.id), [dictation.id])
        XCTAssertEqual(jobs.loadRecoverableCallCount, 1)
        XCTAssertEqual(runtime.loadRecoverableDictationsCallCount, 0)

        state.reprocessDictation(dictation.id)
        let didReprocess = await eventually {
            reprocessor.reprocessCalls == [dictation.id]
        }
        XCTAssertTrue(didReprocess)
    }

    func testRecoveryProjectionReportsPersistenceLoadFailure() async {
        let jobs = AppShellTestDictationJobPersistence()
        jobs.recoverableDictationsLoadError = NSError(
            domain: "recovery-test",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "recovery database unavailable"]
        )

        let state = makeState(jobs: jobs)
        await state.waitForStartup()

        XCTAssertTrue(state.recoverableDictations.isEmpty)
        XCTAssertEqual(state.recoverableDictationsLoadError, "recovery database unavailable")
        XCTAssertTrue(state.diagnosticsText.contains("recovery database unavailable"))
    }

    func testRecoveryProjectionForwardsCoordinatorPublication() async {
        let jobs = AppShellTestDictationJobPersistence()
        let state = makeState(jobs: jobs)
        let dictation = RecoverableDictationSummary(
            id: UUID(),
            createdAt: Date(timeIntervalSince1970: 1),
            state: .interrupted,
            modelID: "whisper.standard",
            languageCode: "de",
            confirmedSampleCount: 0,
            hasConfirmedAudio: false,
            canReprocessAudio: false,
            canResumeTextProcessing: false,
            canReprocessText: true,
            audioReprocessingUnavailableReason: nil,
            failureMessage: nil)
        let recoveryUpdate = expectation(description: "MacAppState forwards recovery coordinator publication")
        recoveryUpdate.assertForOverFulfill = false
        let observation = state.objectWillChange.sink { _ in recoveryUpdate.fulfill() }

        jobs.recoverableDictations = [dictation]
        await state.refreshRecoverableDictations()

        XCTAssertEqual(state.recoverableDictations.map(\.id), [dictation.id])
        await fulfillment(of: [recoveryUpdate], timeout: 1)
        withExtendedLifetime(observation) {}
    }

    func testSpeechModelProjectionForwardsCatalogAndPreservesOperationStoreProgress() async {
        let state = makeState()
        let controller = state.speechModelController
        let operationStore = state.voiceModelOperationStore
        XCTAssertTrue(operationStore === controller.voiceModelOperationStore)
        XCTAssertTrue(operationStore === state.voiceModelOperationStore)

        let stateUpdate = expectation(description: "MacAppState forwards speech-model publication")
        stateUpdate.assertForOverFulfill = false
        let stateObservation = state.objectWillChange.sink { _ in stateUpdate.fulfill() }

        controller.refreshVoiceModelCatalog()

        XCTAssertEqual(state.voiceProviders.map(\.id), controller.voiceProviders.map(\.id))
        XCTAssertEqual(state.voiceModels.map(\.id), controller.voiceModels.map(\.id))
        await fulfillment(of: [stateUpdate], timeout: 1)

        let modelID = LocalVoiceModelCatalog.defaultModelID
        let progress = VoiceModelOperationKind.installing(
            VoiceModelInstallProgress(phase: .downloading, fractionCompleted: 0.42))
        let progressUpdate = expectation(description: "operation store publishes model progress")
        let operationObservation = operationStore.$states
            .dropFirst()
            .filter { $0[modelID] == progress }
            .sink { _ in progressUpdate.fulfill() }

        operationStore.replaceStates([modelID: progress])

        await fulfillment(of: [progressUpdate], timeout: 1)
        XCTAssertEqual(state.voiceModelOperationStore.states[modelID], progress)
        XCTAssertTrue(state.voiceModelOperationStore === operationStore)
        withExtendedLifetime(stateObservation) {}
        withExtendedLifetime(operationObservation) {}
    }

    func testAIModelProjectionForwardsControllerPublication() async {
        let state = makeState()
        let controller = state.aiProviderController
        let catalogUpdate = expectation(description: "MacAppState forwards AI model catalog publication")
        catalogUpdate.assertForOverFulfill = false
        let observation = state.objectWillChange.sink { _ in catalogUpdate.fulfill() }

        controller.rebuildAIProcessingStack(reason: "characterization")

        XCTAssertEqual(state.aiModels.map(\.id), controller.aiModels.map(\.id))
        await fulfillment(of: [catalogUpdate], timeout: 1)
        withExtendedLifetime(observation) {}
    }

    func testSnippetRulesProjectionForwardsControllerPublication() async {
        let state = makeState()
        let rulesUpdate = expectation(description: "MacAppState forwards snippet rule publication")
        rulesUpdate.assertForOverFulfill = false
        let observation = state.objectWillChange.sink { _ in rulesUpdate.fulfill() }

        state.addSnippet(trigger: "brb", replacement: "be right back")

        XCTAssertEqual(state.snippetRules.map(\.trigger), ["brb"])
        await fulfillment(of: [rulesUpdate], timeout: 1)
        withExtendedLifetime(observation) {}
    }

    func testDefaultRuntimeCompositionUsesDistinctJobPersistenceAdapter() {
        let storageRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("runtime-composition-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: storageRoot) }

        let infrastructure = DictationRuntimeFactory.makeInfrastructure(storageRootDirectory: storageRoot)
        let composition = DictationRuntimeFactory.make(storageRootDirectory: storageRoot)

        XCTAssertTrue(infrastructure.maintenanceStore is SQLiteDictationJobMaintenanceStore)
        XCTAssertFalse(composition.runtime is DictationJobPersistenceControlling)
        XCTAssertFalse(composition.runtime is DictationReprocessingControlling)
        XCTAssertTrue(composition.jobs is DictationJobPersistenceAdapter)
        XCTAssertFalse(composition.jobs === composition.runtime)
        XCTAssertTrue(composition.reprocessor is DictationReprocessingController)
        XCTAssertFalse(composition.reprocessor === composition.runtime)
    }

    func testRequestAccessibilityAccessPromptsWithoutOpeningSettingsWhenDenied() async throws {
        let permissions = StubPermissionController(
            microphone: .granted,
            accessibility: .denied
        )
        let runtime = StubDictationRuntime()
        let state = makeState(permissionController: permissions, runtime: runtime)

        state.requestAccessibilityAccessFromSettings()

        let prompted = await eventually {
            runtime.promptAccessibilityTrustCallCount == 1
        }
        XCTAssertTrue(prompted)
        XCTAssertEqual(runtime.openAccessibilitySettingsCallCount, 0)
    }

    func testToggleTranscriptionUsesFinalizeModeWhenClipboardOnlyIsSelected() async {
        let permissions = StubPermissionController(
            microphone: .granted,
            accessibility: .denied
        )
        let runtime = StubDictationRuntime()
        let state = makeState(permissionController: permissions, runtime: runtime)

        state.finalResultDeliveryMode = .clipboardOnly
        state.clipboardFallbackWhenNoTarget = true
        state.simulateKeypresses = true
        state.restoreClipboardAfterPaste = true
        state.autoSendAfterPaste = true
        state.streamingEnabled = true
        state.toggleTranscriptionFromUI()

        let commandCompleted = await eventually { runtime.toggleCalls.count == 1 }
        XCTAssertTrue(commandCompleted)
        XCTAssertEqual(runtime.toggleCalls.count, 1)
        XCTAssertEqual(runtime.toggleCalls.first?.mode, .finalize)
        XCTAssertEqual(runtime.toggleCalls.first?.finalResultDeliveryMode, .clipboardOnly)
        XCTAssertTrue(runtime.toggleCalls.first?.clipboardFallbackWhenNoTarget == true)
        XCTAssertTrue(runtime.toggleCalls.first?.simulateKeypresses == true)
        XCTAssertTrue(runtime.toggleCalls.first?.restoreClipboardAfterPaste == true)
        XCTAssertTrue(runtime.toggleCalls.first?.autoSendAfterPaste == true)
    }

    func testToggleTranscriptionUsesStreamingModeWhenEnabled() async {
        let permissions = StubPermissionController(
            microphone: .granted,
            accessibility: .denied
        )
        let runtime = StubDictationRuntime()
        let state = makeState(permissionController: permissions, runtime: runtime)

        state.finalResultDeliveryMode = .insert
        state.streamingEnabled = true
        state.muteMusicWhileDictating = true
        state.toggleTranscriptionFromUI()

        let commandCompleted = await eventually { runtime.toggleCalls.count == 1 }
        XCTAssertTrue(commandCompleted)
        XCTAssertEqual(runtime.toggleCalls.count, 1)
        XCTAssertEqual(runtime.toggleCalls.first?.mode, .streaming)
        XCTAssertTrue(runtime.toggleCalls.first?.muteMusicWhileDictating == true)
    }

    func testSessionCommandUsesRuntimeStateBeforeUIProjectionUpdates() async {
        let runtime = StubDictationRuntime()
        let state = makeState(runtime: runtime)
        runtime.isSessionRunning = true

        XCTAssertFalse(state.isSessionActive)
        state.toggleTranscriptionFromUI()

        let commandCompleted = await eventually { runtime.toggleCalls.count == 1 }
        XCTAssertTrue(commandCompleted)
        XCTAssertTrue(runtime.startCalls.isEmpty)
    }

    func testHoldToDictateUsesToggleAndReleasesTheSession() async {
        let permissions = StubPermissionController(
            microphone: .granted,
            accessibility: .denied
        )
        let runtime = StubDictationRuntime()
        let state = makeState(permissionController: permissions, runtime: runtime)

        state.holdToDictateEnabled = true
        state.handleHoldShortcutPressed()

        let pressed = await eventually { runtime.toggleCalls.count == 1 }
        XCTAssertTrue(pressed)
        XCTAssertEqual(runtime.toggleCalls.count, 1)
        XCTAssertEqual(runtime.toggleCalls.first?.mode, .streaming)

        runtime.emitSessionActivityChanged(true)
        let becameActive = await eventually {
            state.isSessionActive
        }
        XCTAssertTrue(becameActive)
        state.handleHoldShortcutReleased()

        let released = await eventually {
            runtime.toggleCalls.count == 2
        }
        XCTAssertTrue(released)
        XCTAssertEqual(runtime.toggleCalls.count, 2)
    }

    func testHistoryLoadsAndPrunesAccordingToRetentionPolicy() async {
        let oldEntry = TranscriptHistoryEntry(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
            createdAt: Date().addingTimeInterval(-10 * 24 * 60 * 60),
            text: "old",
            languageCode: "de",
            mode: "finalize"
        )
        let freshEntry = TranscriptHistoryEntry(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!,
            createdAt: Date(),
            text: "fresh",
            languageCode: "de",
            mode: "finalize"
        )
        let historyStore = MemoryHistoryStore(loadResult: [oldEntry, freshEntry])
        let state = makeState(historyStore: historyStore)
        await state.waitForStartup()

        XCTAssertEqual(state.transcriptHistory, [freshEntry, oldEntry])

        state.historyRetentionPolicy = .sevenDays
        let retentionApplied = await eventually {
            state.transcriptHistory == [freshEntry]
        }
        XCTAssertTrue(retentionApplied)
        XCTAssertEqual(state.transcriptHistory, [freshEntry])
    }

    func testFinalTranscriptEventIsPersistedIntoHistory() async {
        let historyStore = MemoryHistoryStore(loadResult: [])
        let runtime = StubDictationRuntime()
        let state = makeState(runtime: runtime, historyStore: historyStore)

        runtime.emitFinalTranscript(
            FinalTranscriptEvent(
                text: "  Hallo Welt  ",
                languageCode: "de",
                mode: .streaming,
                deliveryOutcome: .inserted
            )
        )

        let persisted = await eventually {
            state.transcriptHistory.first?.text == "Hallo Welt"
        }
        XCTAssertTrue(persisted)
        XCTAssertEqual(state.transcriptHistory.first?.text, "Hallo Welt")
        XCTAssertEqual(state.transcriptHistory.first?.mode, "streaming")
    }

    func testHistoryProjectionForwardsControllerPublication() async {
        let runtime = StubDictationRuntime()
        let state = makeState(runtime: runtime)
        let historyUpdate = expectation(description: "MacAppState forwards history publication")
        historyUpdate.assertForOverFulfill = false
        let observation = state.objectWillChange.sink { _ in historyUpdate.fulfill() }

        runtime.emitFinalTranscript(
            FinalTranscriptEvent(
                text: "Projectionsergebnis",
                languageCode: "de",
                mode: .finalize,
                deliveryOutcome: .inserted
            )
        )

        let projected = await eventually {
            state.transcriptHistory.first?.text == "Projectionsergebnis"
        }
        XCTAssertTrue(projected)
        await fulfillment(of: [historyUpdate], timeout: 1)
        XCTAssertEqual(state.transcriptHistory.first?.text, "Projectionsergebnis")
        withExtendedLifetime(observation) {}
    }

    func testPersonalDictionaryProjectionForwardsControllerPublication() async {
        let state = makeState()
        XCTAssertTrue(state.dictionaryTerms.isEmpty)
        XCTAssertTrue(state.dictionaryReviewQueue.isEmpty)

        let dictionaryUpdate = expectation(description: "MacAppState forwards dictionary publication")
        dictionaryUpdate.assertForOverFulfill = false
        let observation = state.objectWillChange.sink { _ in dictionaryUpdate.fulfill() }

        state.addDictionaryTerm("Cortexa", category: .companyJargon, languageCode: "de")

        await fulfillment(of: [dictionaryUpdate], timeout: 1)
        XCTAssertEqual(state.dictionaryTerms.first?.term, "Cortexa")
        XCTAssertTrue(state.dictionaryReviewQueue.isEmpty)
        withExtendedLifetime(observation) {}
    }

    func testDictionaryAutoAddSettingProjectsAndForwardsControllerPublication() async {
        let state = makeState()
        await state.waitForStartup()
        XCTAssertFalse(state.dictionaryAutoAddEnabled)

        let dictionarySettingUpdate = expectation(description: "MacAppState forwards dictionary setting publication")
        dictionarySettingUpdate.assertForOverFulfill = false
        let observation = state.objectWillChange.sink { _ in dictionarySettingUpdate.fulfill() }

        state.dictionaryAutoAddEnabled = true

        XCTAssertTrue(state.dictionaryAutoAddEnabled)
        await fulfillment(of: [dictionarySettingUpdate], timeout: 1)
        withExtendedLifetime(observation) {}
    }

    func testMacAppStateConnectsRuntimeThroughInjectedBridge() {
        let permissions = StubPermissionController(
            microphone: .granted,
            accessibility: .granted
        )
        let historyStore = MemoryHistoryStore(loadResult: [])
        let runtime = StubDictationRuntime()
        let bridge = SpyDictationRuntimeEventBridge()
        let state = makeState(
            permissionController: permissions,
            runtime: runtime,
            historyStore: historyStore,
            runtimeEventBridge: bridge
        )

        XCTAssertTrue(bridge.connectedRuntime === runtime)

        bridge.handlers?.handleStatus(.recording)
        XCTAssertEqual(state.recordingStatus, .recording)

        bridge.handlers?.handleTranscript("Zwischenstand")
        XCTAssertEqual(state.lastTranscript, "Zwischenstand")

        bridge.handlers?.handleSessionActivityChanged(true)
        XCTAssertTrue(state.isSessionActive)

        bridge.handlers?.handleFinalTranscript(
            FinalTranscriptEvent(
                text: "Bridge Ergebnis",
                languageCode: "de",
                mode: .finalize,
                deliveryOutcome: .inserted
            )
        )
        XCTAssertEqual(state.transcriptHistory.first?.text, "Bridge Ergebnis")

        bridge.handlers?.handleSessionActivityChanged(false)
        XCTAssertFalse(state.isSessionActive)

        permissions.microphoneStatusValue = .denied
        bridge.handlers?.handlePermissionInteractionFinished()
        XCTAssertEqual(state.microphonePermissionStatus, .denied)
    }

    func testRuntimeStatusProjectionForwardsChangeNotificationToAppShell() async {
        let bridge = SpyDictationRuntimeEventBridge()
        let state = makeState(runtimeEventBridge: bridge)
        var observedChangeCount = 0
        let observation = state.objectWillChange.sink { _ in observedChangeCount += 1 }
        let initialChangeCount = observedChangeCount

        bridge.handlers?.handleStatus(.recording)

        XCTAssertEqual(state.recordingStatus, .recording)
        let forwardedChange = await eventually { observedChangeCount > initialChangeCount }
        XCTAssertTrue(forwardedChange)
        withExtendedLifetime(observation) {}
    }

    func testHistorySettingsWindowHelpersRouteTabs() {
        let state = makeState()
        var openCount = 0
        state.bindOpenSettingsHandler { openCount += 1 }

        state.openHistorySettingsWindow()
        XCTAssertEqual(state.selectedSettingsTab, .history)

        state.openAISettingsWindow()
        XCTAssertEqual(state.selectedSettingsTab, .ai)
        XCTAssertEqual(openCount, 2)
    }

    func testRemoteProviderSelectionKeepsStoredKeyOutOfTheDraftAndSupportsInPlaceEditing() {
        let provider = AIRemoteProviderConfiguration.template(for: .openAI)
        let secretStore = StubSecretStore()
        secretStore.keys[provider.id] = "stored-key"
        let secondProvider = AIRemoteProviderConfiguration.template(for: .ollama)
        let state = makeState(
            secretStore: secretStore,
            remoteProviders: [provider, secondProvider],
            selectedRemoteProviderID: provider.id)

        XCTAssertEqual(state.remoteProviderAPIKeyDraft, "")
        XCTAssertEqual(secretStore.loadCalls, [])
        XCTAssertEqual(secretStore.keys[provider.id], "stored-key")

        state.remoteProviderAPIKeyDraft = "unsaved draft"
        state.selectRemoteProvider(id: secondProvider.id)
        XCTAssertEqual(state.remoteProviderAPIKeyDraft, "")
        XCTAssertEqual(secretStore.loadCalls, [])

        state.updateSelectedRemoteProvider { $0.displayName = "Renamed API" }
        XCTAssertEqual(
            state.remoteProviders.first(where: { $0.id == secondProvider.id })?.displayName,
            "Renamed API")
    }

    func testSavingSelectedRemoteProviderAPIKeyPersistsAndBlankInputKeepsIt() {
        let provider = AIRemoteProviderConfiguration.template(for: .openAI)
        let secretStore = StubSecretStore()
        let state = makeState(
            secretStore: secretStore,
            remoteProviders: [provider],
            selectedRemoteProviderID: provider.id)
        state.remoteProviderAPIKeyDraft = "  fresh-key  "
        state.saveSelectedRemoteProviderAPIKey()

        XCTAssertEqual(secretStore.saveCalls.last?.providerID, provider.id)
        XCTAssertEqual(secretStore.keys[provider.id], "fresh-key")

        state.remoteProviderAPIKeyDraft = ""
        state.saveSelectedRemoteProviderAPIKey()

        XCTAssertTrue(secretStore.removeCalls.isEmpty)
        XCTAssertEqual(secretStore.keys[provider.id], "fresh-key")

        state.removeSelectedRemoteProviderAPIKey()

        XCTAssertEqual(secretStore.removeCalls.last, provider.id)
        XCTAssertNil(secretStore.keys[provider.id])
    }

    func testRemovingSelectedRemoteProviderClearsSelectionAndKey() {
        let provider = AIRemoteProviderConfiguration.template(for: .openAI)
        let secretStore = StubSecretStore()
        secretStore.keys[provider.id] = "stored-key"
        let state = makeState(
            secretStore: secretStore,
            remoteProviders: [provider],
            selectedRemoteProviderID: provider.id)
        state.removeSelectedRemoteProvider()

        XCTAssertEqual(secretStore.removeCalls, [provider.id])
        XCTAssertTrue(state.remoteProviders.isEmpty)
        XCTAssertNil(state.selectedRemoteProviderID)
    }

    func testApproveDictionaryCandidatePromotesItIntoTheDictionary() {
        let state = makeState()

        state.queueDictionaryCandidate(
            "Leon Stadler",
            category: .personName,
            languageCode: "de"
        )

        guard let candidate = state.dictionaryReviewQueue.first else {
            XCTFail("Expected queued dictionary candidate")
            return
        }

        state.approveDictionaryCandidate(candidate.id)

        XCTAssertEqual(state.dictionaryTerms.count, 1)
        XCTAssertEqual(state.dictionaryTerms.first?.term, "Leon Stadler")
        XCTAssertEqual(state.dictionaryTerms.first?.category, .personName)
        XCTAssertEqual(state.dictionaryTerms.first?.source, .auto)
        XCTAssertEqual(state.dictionaryTerms.first?.languageCode, "de")
        XCTAssertTrue(state.dictionaryReviewQueue.isEmpty)
    }

    func testUpdateDictionaryTermEditsTextCategoryAndLanguageWithoutChangingSource() {
        let state = makeState()

        state.addDictionaryTerm(
            "Cortexa",
            category: .companyJargon,
            source: .auto,
            languageCode: "de"
        )

        guard let term = state.dictionaryTerms.first else {
            XCTFail("Expected dictionary term")
            return
        }

        state.updateDictionaryTerm(
            termID: term.id,
            term: "Cortexa App",
            category: .custom,
            languageCode: "en"
        )

        XCTAssertEqual(state.dictionaryTerms.count, 1)
        XCTAssertEqual(state.dictionaryTerms.first?.id, term.id)
        XCTAssertEqual(state.dictionaryTerms.first?.term, "Cortexa App")
        XCTAssertEqual(state.dictionaryTerms.first?.category, .custom)
        XCTAssertEqual(state.dictionaryTerms.first?.source, .auto)
        XCTAssertEqual(state.dictionaryTerms.first?.languageCode, "en")
    }

    func testRejectDictionaryCandidateRemovesOnlyTheMatchingQueueEntry() {
        let state = makeState()

        state.queueDictionaryCandidate("Leon Stadler", category: .personName, languageCode: "de")
        state.queueDictionaryCandidate("WisprLocal", category: .companyJargon)

        guard let rejectedCandidate = state.dictionaryReviewQueue.first(where: {
            $0.proposedTerm == "WisprLocal"
        }) else {
            XCTFail("Expected queued dictionary candidate")
            return
        }

        state.rejectDictionaryCandidate(rejectedCandidate.id)

        XCTAssertEqual(state.dictionaryReviewQueue.count, 1)
        XCTAssertEqual(state.dictionaryReviewQueue.first?.proposedTerm, "Leon Stadler")
        XCTAssertTrue(state.dictionaryTerms.isEmpty)
    }

    func testAddRemoteProviderReusesExistingPreset() {
        let existing = AIRemoteProviderConfiguration.template(for: .ollama)
        let state = makeState(remoteProviders: [existing], selectedRemoteProviderID: nil)

        state.addRemoteProvider(preset: .ollama)

        XCTAssertEqual(state.remoteProviders.count, 1)
        XCTAssertEqual(state.selectedRemoteProviderID, existing.id)
    }

    func testMacAppStateWiresHotkeyCallbacksToFacadeActions() async {
        let permissions = StubPermissionController(
            microphone: .granted,
            accessibility: .granted
        )
        let runtime = StubDictationRuntime()
        let hotkeyManager = StubGlobalHotkeyManager()
        let state = makeState(
            permissionController: permissions,
            runtime: runtime,
            hotkeyManager: hotkeyManager
        )

        XCTAssertNotNil(hotkeyManager.onToggle)
        XCTAssertNotNil(hotkeyManager.onHoldPress)
        XCTAssertNotNil(hotkeyManager.onHoldRelease)
        XCTAssertNotNil(hotkeyManager.onCancel)
        XCTAssertNotNil(hotkeyManager.onModeSwitch)

        let togglesBeforeToggleShortcut = runtime.toggleCalls.count
        hotkeyManager.onToggle?()
        let toggled = await eventually {
            runtime.toggleCalls.count == togglesBeforeToggleShortcut + 1
        }
        XCTAssertTrue(toggled)
        XCTAssertEqual(runtime.toggleCalls.count, togglesBeforeToggleShortcut + 1)

        state.holdToDictateEnabled = true
        let togglesBeforeHoldPress = runtime.toggleCalls.count
        hotkeyManager.onHoldPress?()
        let holdPressed = await eventually {
            runtime.toggleCalls.count == togglesBeforeHoldPress + 1
        }
        XCTAssertTrue(holdPressed)
        XCTAssertEqual(runtime.toggleCalls.count, togglesBeforeHoldPress + 1)
        runtime.emitSessionActivityChanged(true)
        let becameActive = await eventually {
            state.isSessionActive
        }
        XCTAssertTrue(becameActive)
        let togglesBeforeHoldRelease = runtime.toggleCalls.count
        hotkeyManager.onHoldRelease?()
        let released = await eventually {
            runtime.toggleCalls.count == togglesBeforeHoldRelease + 1
        }
        XCTAssertTrue(released)
        XCTAssertEqual(runtime.toggleCalls.count, togglesBeforeHoldRelease + 1)

        let cancelsBefore = runtime.cancelCallCount
        hotkeyManager.onCancel?()
        let cancelled = await eventually { runtime.cancelCallCount == cancelsBefore + 1 }
        XCTAssertTrue(cancelled)
        XCTAssertEqual(runtime.cancelCallCount, cancelsBefore + 1)

        let previousStreaming = state.streamingEnabled
        hotkeyManager.onModeSwitch?()
        XCTAssertEqual(state.streamingEnabled, !previousStreaming)
    }

    func testHotkeyPreferenceProjectionPersistsAndRegistersExactlyOncePerChange() async {
        let hotkeyManager = StubGlobalHotkeyManager()
        let state = makeState(hotkeyManager: hotkeyManager)
        var observedChanges = 0
        let observation = state.objectWillChange.sink { _ in observedChanges += 1 }
        defer { observation.cancel() }

        XCTAssertEqual(hotkeyManager.registerCalls.count, 1)
        state.selectedHotkey = .optionShiftSpace

        XCTAssertEqual(state.selectedHotkey, .optionShiftSpace)
        XCTAssertEqual(hotkeyManager.registerCalls.count, 2)
        XCTAssertEqual(hotkeyManager.registerCalls.last?.shortcut, .optionShiftSpace)
        XCTAssertTrue(hotkeyManager.registerCalls.last?.force == true)
        let projectedChange = await eventually { observedChanges > 0 }
        XCTAssertTrue(projectedChange)
    }

    func testAudioProcessingSettingsProjectIntoImmutableStartConfiguration() async {
        let state = makeState()
        var observedChanges = 0
        let observation = state.objectWillChange.sink { _ in observedChanges += 1 }
        defer { observation.cancel() }

        let capturedConfiguration = state.audioProcessingConfiguration
        state.automaticMicrophoneGainBoost = true
        state.silenceRemovalEnabled = true
        state.dynamicNormalizationEnabled = true
        state.noiseSuppressionLevel = 0.6

        XCTAssertTrue(state.automaticMicrophoneGainBoost)
        XCTAssertTrue(state.silenceRemovalEnabled)
        XCTAssertTrue(state.dynamicNormalizationEnabled)
        XCTAssertEqual(state.audioProcessingConfiguration.noiseSuppressionLevel, Float(0.6))
        XCTAssertEqual(
            capturedConfiguration,
            AudioProcessingConfiguration(noiseSuppressionLevel: 0.35))
        let projectedChange = await eventually { observedChanges > 0 }
        XCTAssertTrue(projectedChange)
    }

    func testTextDeliverySettingsProjectToUIAndStartOptions() async {
        let runtime = StubDictationRuntime()
        let state = makeState(runtime: runtime)
        var observedChanges = 0
        let observation = state.objectWillChange.sink { _ in observedChanges += 1 }
        defer { observation.cancel() }

        state.finalResultDeliveryMode = .clipboardOnly
        state.clipboardFallbackWhenNoTarget = true
        state.simulateKeypresses = true
        state.restoreClipboardAfterPaste = true
        state.autoSendAfterPaste = true

        XCTAssertEqual(state.finalResultDeliveryMode, .clipboardOnly)
        XCTAssertTrue(state.clipboardFallbackWhenNoTarget)
        XCTAssertTrue(state.simulateKeypresses)
        XCTAssertTrue(state.restoreClipboardAfterPaste)
        XCTAssertTrue(state.autoSendAfterPaste)
        state.toggleTranscriptionFromUI()

        let commandCompleted = await eventually { runtime.toggleCalls.count == 1 }
        XCTAssertTrue(commandCompleted)
        let options = runtime.toggleCalls[0]
        XCTAssertEqual(options.finalResultDeliveryMode, .clipboardOnly)
        XCTAssertTrue(options.clipboardFallbackWhenNoTarget)
        XCTAssertTrue(options.simulateKeypresses)
        XCTAssertTrue(options.restoreClipboardAfterPaste)
        XCTAssertTrue(options.autoSendAfterPaste)
        let projectedChange = await eventually { observedChanges > 0 }
        XCTAssertTrue(projectedChange)
    }

    func testAppLifecycleSettingsProjectToUIAndNotifyChanges() async {
        let state = makeState()
        let showInDock = state.showInDock
        let launchOnLoginEnabled = state.launchOnLoginEnabled
        var observedChanges = 0
        let observation = state.objectWillChange.sink { _ in observedChanges += 1 }
        defer { observation.cancel() }

        state.automaticallyCheckForUpdates = !state.automaticallyCheckForUpdates

        XCTAssertEqual(state.showInDock, showInDock)
        XCTAssertEqual(state.launchOnLoginEnabled, launchOnLoginEnabled)
        let projectedChange = await eventually { observedChanges > 0 }
        XCTAssertTrue(projectedChange)
    }

    func testMenuBarPresentationSettingsProjectToUIAndNotifyChanges() async {
        let state = makeState()
        var observedChanges = 0
        let observation = state.objectWillChange.sink { _ in observedChanges += 1 }
        defer { observation.cancel() }

        state.showMenuBarShortcutHints = true
        state.compactMenuBarDesign = true
        state.visibleMenuBarLanguages = ["de", "invalid"]

        XCTAssertTrue(state.showMenuBarShortcutHints)
        XCTAssertTrue(state.compactMenuBarDesign)
        XCTAssertEqual(state.visibleMenuBarLanguages, ["de"])
        let projectedChange = await eventually { observedChanges > 0 }
        XCTAssertTrue(projectedChange)
    }

    func testSpeechModelCatalogValuesProjectFromControllerAndMenuBarAddsVisibilityFilter() {
        let state = makeState()

        XCTAssertEqual(state.selectedVoiceModel?.id, state.speechModelController.selectedVoiceModel?.id)
        XCTAssertEqual(state.activeVoiceModel?.id, state.speechModelController.activeVoiceModel?.id)
        XCTAssertEqual(
            state.selectedVoiceModelLanguageOptions,
            state.speechModelController.selectedVoiceModelLanguageOptions)
        XCTAssertEqual(
            state.selectedVoiceModelSupportsTranslation,
            state.speechModelController.selectedVoiceModelSupportsTranslation)
        XCTAssertEqual(
            state.selectedVoiceModelSupportsLiveTranscription,
            state.speechModelController.selectedVoiceModelSupportsLiveTranscription)
        XCTAssertEqual(
            state.speechTranslationUnavailableReason,
            state.speechModelController.speechTranslationUnavailableReason)
        XCTAssertEqual(
            state.selectedVoiceModelLanguageHintText,
            state.speechModelController.selectedVoiceModelLanguageHintText)
        XCTAssertEqual(
            state.selectedLanguageVoiceOverride,
            state.speechModelController.selectedLanguageVoiceOverride)

        state.visibleMenuBarLanguages = [DictationLanguage.german.rawValue]
        XCTAssertEqual(state.visibleMenuBarLanguages, [DictationLanguage.german.rawValue])

        XCTAssertEqual(
            state.menuBarLanguageOptions,
            state.selectedVoiceModelLanguageOptions.filter {
                $0 == .auto || $0 == state.selectedLanguage || $0 == .german
            })
    }

    func testDebugModeProjectsFromDiagnosticsControllerAndNotifiesChanges() async {
        let state = makeState()
        var observedChanges = 0
        let observation = state.objectWillChange.sink { _ in observedChanges += 1 }
        defer { observation.cancel() }

        state.debugModeEnabled = true

        XCTAssertTrue(state.debugModeEnabled)
        XCTAssertTrue(state.debugLogText.contains("debug-mode.enabled"))
        let projectedChange = await eventually { observedChanges > 0 }
        XCTAssertTrue(projectedChange)
    }

    func testSoundFeedbackSettingsProjectToUIAndNotifyChanges() async {
        let state = makeState()
        var observedChanges = 0
        let observation = state.objectWillChange.sink { _ in observedChanges += 1 }
        defer { observation.cancel() }

        state.soundEffectsEnabled = true
        state.soundEffectsVolume = 37.5

        XCTAssertTrue(state.soundEffectsEnabled)
        XCTAssertEqual(state.soundEffectsVolume, 37.5)
        XCTAssertEqual(
            state.soundFeedbackConfiguration,
            SoundFeedbackConfiguration(enabled: true, volume: 37.5))
        let projectedChange = await eventually { observedChanges > 0 }
        XCTAssertTrue(projectedChange)
    }

    func testVoiceModelActiveDurationProjectsToRuntimeAndNotifiesChanges() async {
        let runtime = StubDictationRuntime()
        let state = makeState(runtime: runtime)
        var observedChanges = 0
        let observation = state.objectWillChange.sink { _ in observedChanges += 1 }
        defer { observation.cancel() }

        state.voiceModelActiveDuration = .fiveMinutes

        XCTAssertEqual(state.voiceModelActiveDuration, .fiveMinutes)
        XCTAssertEqual(runtime.setVoiceModelActiveDurationCalls, [.fiveMinutes])
        let projectedChange = await eventually { observedChanges > 0 }
        XCTAssertTrue(projectedChange)
    }

    private func makeState(
        permissionController: StubPermissionController = StubPermissionController(),
        runtime: StubDictationRuntime = StubDictationRuntime(),
        jobs: DictationJobPersistenceControlling? = nil,
        reprocessor: DictationReprocessingControlling? = nil,
        hotkeyManager: GlobalHotkeyRegistering = StubGlobalHotkeyManager(),
        historyStore: MemoryHistoryStore = MemoryHistoryStore(loadResult: []),
        secretStore: StubSecretStore = StubSecretStore(),
        remoteProviders: [AIRemoteProviderConfiguration] = [],
        selectedRemoteProviderID: String? = nil,
        runtimeEventBridge: DictationRuntimeEventBridging = DictationRuntimeEventBridge()
    ) -> MacAppState {
        let defaultsName = "AppShellSupportTests.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: defaultsName)!
        userDefaults.removePersistentDomain(forName: defaultsName)
        if !remoteProviders.isEmpty,
           let encodedProviders = try? JSONEncoder().encode(remoteProviders) {
            userDefaults.set(encodedProviders, forKey: MacAppPreferencesStore.Keys.remoteProviders)
        }
        userDefaults.set(
            selectedRemoteProviderID,
            forKey: MacAppPreferencesStore.Keys.selectedRemoteProviderID)
        let fileManager = FileManager.default
        let storageRootDirectory = fileManager.temporaryDirectory
            .appendingPathComponent("AppShellSupportTests", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? fileManager.createDirectory(
            at: storageRootDirectory,
            withIntermediateDirectories: true
        )
        addTeardownBlock {
            try? fileManager.removeItem(at: storageRootDirectory)
        }
        let resolvedJobs: DictationJobPersistenceControlling = jobs ?? runtime
        let resolvedReprocessor: DictationReprocessingControlling = reprocessor ?? runtime

        return MacAppState(
            userDefaults: userDefaults,
            permissionController: permissionController,
            dictationRuntime: runtime,
            dictationJobs: resolvedJobs,
            dictationReprocessor: resolvedReprocessor,
            runtimeEventBridge: runtimeEventBridge,
            hotkeyManager: hotkeyManager,
            historyStore: historyStore,
            aiRemoteProviderSecretStore: secretStore,
            storageRootDirectory: storageRootDirectory,
            skipStartupSystemHooks: true
        )
    }

    private func eventually(
        timeoutNanoseconds: UInt64 = 1_000_000_000,
        pollNanoseconds: UInt64 = 25_000_000,
        condition: () -> Bool
    ) async -> Bool {
        let deadline = DispatchTime.now().uptimeNanoseconds + timeoutNanoseconds
        while DispatchTime.now().uptimeNanoseconds < deadline {
            if condition() {
                return true
            }
            try? await Task.sleep(nanoseconds: pollNanoseconds)
        }
        return condition()
    }
}

private final class StubPermissionController: PermissionControlling {
    var microphoneStatusValue: PermissionStatus
    var accessibilityStatusValue: PermissionStatus

    init(
        microphone: PermissionStatus = .granted,
        accessibility: PermissionStatus = .granted
    ) {
        self.microphoneStatusValue = microphone
        self.accessibilityStatusValue = accessibility
    }

    func microphoneStatus() -> PermissionStatus {
        microphoneStatusValue
    }

    func accessibilityStatus() -> PermissionStatus {
        accessibilityStatusValue
    }
}

private final class StubDictationRuntime: DictationRuntimeControlling, DictationJobPersistenceControlling, DictationReprocessingControlling, @unchecked Sendable {
    func bindFocusedTarget() {}
    var isSessionRunning = false
    var onStatus: ((DictationRuntimeStatus) -> Void)?
    var onDiagnostic: ((String) -> Void)?
    var onDebugEvent: ((String) -> Void)?
    var onTranscript: ((String) -> Void)?
    var onFinalTranscript: ((FinalTranscriptEvent) -> Void)?
    var onSessionActivityChanged: ((Bool) -> Void)?
    var onPermissionInteractionFinished: (() -> Void)?

    private(set) var prepareRuntimeCallCount = 0
    private(set) var setVoiceModelActiveDurationCalls: [VoiceModelActiveDuration] = []
    private(set) var startCalls: [DictationStartOptions] = []
    private(set) var toggleCalls: [DictationStartOptions] = []
    private(set) var cancelCallCount = 0
    private(set) var openMicrophoneSettingsCallCount = 0
    private(set) var openAccessibilitySettingsCallCount = 0
    private(set) var promptAccessibilityTrustCallCount = 0
    private(set) var importedHistoryEntries: [TranscriptHistoryEntry] = []
    private(set) var deletedHistoryJobIDs: [UUID] = []
    private(set) var loadRecoverableDictationsCallCount = 0
    var pendingDeletionCleanupError: Error?
    var pendingDeletionIDs: [UUID] = []
    private let startupMaintenanceGateLock = NSLock()
    private var startupMaintenanceGateStorage: DispatchSemaphore?
    private var hasReachedStartupMaintenanceGateStorage = false
    var startupMaintenanceGate: DispatchSemaphore? {
        get {
            startupMaintenanceGateLock.lock()
            defer { startupMaintenanceGateLock.unlock() }
            return startupMaintenanceGateStorage
        }
        set {
            startupMaintenanceGateLock.lock()
            defer { startupMaintenanceGateLock.unlock() }
            startupMaintenanceGateStorage = newValue
        }
    }
    var hasReachedStartupMaintenanceGate: Bool {
        startupMaintenanceGateLock.lock()
        defer { startupMaintenanceGateLock.unlock() }
        return hasReachedStartupMaintenanceGateStorage
    }
    var orphanedAudioCount = 0
    var interruptedJobIDs: [UUID] = []
    private(set) var startupMaintenanceOrder: [String] = []
    private(set) var appliedAudioRetentionPolicy: AudioRetentionPolicy?

    func beginModelRemoval(modelID: String) throws -> SpeechModelRemovalLease {
        SpeechModelRemovalLease(modelID: modelID, token: UUID())
    }
    func endModelRemoval(_ lease: SpeechModelRemovalLease) {}
    func deleteHistoryJob(id: UUID) throws { deletedHistoryJobIDs.append(id) }
    func markOrphanedJobsInterrupted() throws -> [UUID] {
        startupMaintenanceOrder.append("interrupted-jobs")
        return interruptedJobIDs
    }
    func loadRecoverableDictations() throws -> [RecoverableDictationSummary] {
        loadRecoverableDictationsCallCount += 1
        return []
    }
    func loadCompletedHistoryEntries() throws -> [TranscriptHistoryEntry] { importedHistoryEntries }
    func importLegacyHistoryEntries(_ entries: [TranscriptHistoryEntry]) throws -> Int {
        importedHistoryEntries = entries
        return entries.count
    }
    func setAudioRetentionPolicy(_ policy: AudioRetentionPolicy) {
        startupMaintenanceOrder.append("retention")
        appliedAudioRetentionPolicy = policy
    }
    func cleanupPendingJobDeletions() throws -> [UUID] {
        startupMaintenanceGateLock.lock()
        let startupMaintenanceGate = startupMaintenanceGateStorage
        if startupMaintenanceGate != nil {
            hasReachedStartupMaintenanceGateStorage = true
        }
        startupMaintenanceGateLock.unlock()
        startupMaintenanceGate?.wait()
        startupMaintenanceOrder.append("pending-deletions")
        if let pendingDeletionCleanupError { throw pendingDeletionCleanupError }
        return pendingDeletionIDs
    }
    func cleanupOrphanedAudioArtifacts() throws -> Int {
        startupMaintenanceOrder.append("orphaned-audio")
        return orphanedAudioCount
    }
    func reprocessDictation(jobID: UUID) async throws {}
    func finishDictationAndPrepareForTermination() async {}
    func saveDictationAndPrepareForTermination() async { await cancel() }
    func prepareRuntime() {
        prepareRuntimeCallCount += 1
    }

    func prepareRuntimeIfModelAvailable() {
        prepareRuntimeCallCount += 1
    }

    func setVoiceModelActiveDuration(_ duration: VoiceModelActiveDuration) {
        setVoiceModelActiveDurationCalls.append(duration)
    }

    func toggle(options: DictationStartOptions) async {
        toggleCalls.append(options)
    }

    func cancel() async {
        cancelCallCount += 1
    }

    func start(options: DictationStartOptions) async {
        startCalls.append(options)
    }

    func openMicrophoneSettings() {
        openMicrophoneSettingsCallCount += 1
    }

    func openAccessibilitySettings() {
        openAccessibilitySettingsCallCount += 1
    }

    func promptAccessibilityTrustFromUser() {
        promptAccessibilityTrustCallCount += 1
    }

    func setAIProcessingService(_ service: AIProcessingService) {}

    func emitSessionActivityChanged(_ isActive: Bool) {
        isSessionRunning = isActive
        onSessionActivityChanged?(isActive)
    }

    func emitFinalTranscript(_ event: FinalTranscriptEvent) {
        onFinalTranscript?(event)
    }
}

private final class StubSecretStore: AIRemoteProviderSecretStoring, @unchecked Sendable {
    var keys: [String: String] = [:]
    private(set) var saveCalls: [(providerID: String, key: String)] = []
    private(set) var removeCalls: [String] = []
    private(set) var loadCalls: [String] = []

    func hasAPIKey(providerID: String) -> Bool {
        guard let key = keys[providerID] else { return false }
        return !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func saveAPIKey(_ key: String, providerID: String) throws {
        keys[providerID] = key
        saveCalls.append((providerID: providerID, key: key))
    }

    func loadAPIKey(providerID: String) -> String? {
        loadCalls.append(providerID)
        return keys[providerID]
    }

    func removeAPIKey(providerID: String) {
        keys.removeValue(forKey: providerID)
        removeCalls.append(providerID)
    }
}

private final class MemoryHistoryStore: TranscriptHistoryStoring, @unchecked Sendable {
    var loadResult: [TranscriptHistoryEntry]
    private(set) var retiredLegacyHistoryCallCount = 0

    init(loadResult: [TranscriptHistoryEntry]) {
        self.loadResult = loadResult
    }

    func load() throws -> [TranscriptHistoryEntry] {
        loadResult
    }

    func retireLegacyHistory() throws {
        retiredLegacyHistoryCallCount += 1
    }

    func exportText(entries: [TranscriptHistoryEntry], to destinationURL: URL) throws {
        let output = entries.reversed().map { $0.text }.joined(separator: "\n")
        try output.write(to: destinationURL, atomically: true, encoding: .utf8)
    }
}

private final class SpyDictationRuntimeEventBridge: DictationRuntimeEventBridging {
    private(set) weak var connectedRuntime: DictationRuntimeControlling?
    private(set) var handlers: DictationRuntimeEventHandlers?

    func connect(
        runtime: DictationRuntimeControlling,
        handlers: DictationRuntimeEventHandlers
    ) {
        connectedRuntime = runtime
        self.handlers = handlers
    }
}

private final class StubGlobalHotkeyManager: GlobalHotkeyRegistering {
    var onBindTarget: (() -> Void)?
    func registerBindTargetShortcut(_ shortcut: HotkeyBinding?) -> Bool { true }
    var onToggle: (() -> Void)?
    var onHoldPress: (() -> Void)?
    var onHoldRelease: (() -> Void)?
    var onCancel: (() -> Void)?
    var onModeSwitch: (() -> Void)?
    private(set) var registerCalls: [RegisterCall] = []

    struct RegisterCall {
        let shortcut: HotkeyBinding
        let force: Bool
    }

    @discardableResult
    func register(
        shortcut: HotkeyBinding,
        shortcutEnabled: Bool,
        holdShortcut: HotkeyBinding?,
        holdEnabled: Bool,
        cancelShortcut: HotkeyBinding?,
        cancelEnabled: Bool,
        modeShortcut: HotkeyBinding?,
        modeEnabled: Bool,
        force: Bool
    ) -> Bool {
        registerCalls.append(RegisterCall(shortcut: shortcut, force: force))
        return true
    }
}
#endif
