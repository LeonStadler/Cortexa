#if canImport(XCTest)
    import AVFoundation
    import XCTest
    @testable import AppShellSupport

    @MainActor
    final class PermissionCoordinatorTests: XCTestCase {
        func testRefreshPermissionStatesMapsStatusesAndLogsDebugOutput() {
            let permissions = AppShellTestPermissionController()
            permissions.microphoneStatusValue = .restricted
            permissions.accessibilityStatusValue = .denied

            var diagnostics: [String] = []
            var debugMessages: [String] = []
            var hotkeyRegistrations: [Bool] = []

            let coordinator = makeCoordinator(
                permissionController: permissions,
                registerSelectedHotkey: { hotkeyRegistrations.append($0) },
                appendDiagnostic: { diagnostics.append($0) },
                appendDebug: { debugMessages.append($0) },
                isDebugModeEnabled: { true }
            )

            coordinator.refreshPermissionStates()

            XCTAssertEqual(coordinator.microphonePermissionStatus, .restricted)
            XCTAssertEqual(coordinator.accessibilityPermissionStatus, .denied)
            XCTAssertTrue(hotkeyRegistrations.isEmpty)
            XCTAssertTrue(debugMessages.contains { $0.contains("permissions.microphone") })
            XCTAssertTrue(diagnostics.isEmpty)
        }

        func testRefreshPermissionsAfterExternalEventRegistersHotkeyWhenStatusChanges() {
            let permissions = AppShellTestPermissionController()
            permissions.microphoneStatusValue = .granted
            permissions.accessibilityStatusValue = .granted

            var diagnostics: [String] = []
            var debugMessages: [String] = []
            var hotkeyRegistrations: [Bool] = []

            let coordinator = makeCoordinator(
                permissionController: permissions,
                registerSelectedHotkey: { hotkeyRegistrations.append($0) },
                appendDiagnostic: { diagnostics.append($0) },
                appendDebug: { debugMessages.append($0) },
                isDebugModeEnabled: { false }
            )

            coordinator.refreshPermissionStates()
            permissions.microphoneStatusValue = .denied
            coordinator.refreshPermissionsAfterExternalEvent(reason: "permission-poll")

            XCTAssertEqual(coordinator.microphonePermissionStatus, .denied)
            XCTAssertEqual(coordinator.accessibilityPermissionStatus, .granted)
            XCTAssertEqual(hotkeyRegistrations, [true])
            XCTAssertEqual(diagnostics, ["Berechtigungen geändert (permission-poll)"])
            XCTAssertTrue(debugMessages.isEmpty)
        }

        func testOnlyChangedAccessibilityPermissionReRegistersHotkeysOnce() {
            let permissions = AppShellTestPermissionController()
            permissions.accessibilityStatusValue = .denied
            var registrations: [Bool] = []
            let coordinator = makeCoordinator(
                permissionController: permissions,
                registerSelectedHotkey: { registrations.append($0) },
                appendDiagnostic: { _ in },
                appendDebug: { _ in },
                isDebugModeEnabled: { false }
            )
            coordinator.refreshPermissionStates()
            permissions.accessibilityStatusValue = .granted
            XCTAssertTrue(coordinator.refreshPermissionsAfterExternalEvent(reason: "app-active"))
            XCTAssertFalse(coordinator.refreshPermissionsAfterExternalEvent(reason: "permission-poll"))
            XCTAssertEqual(registrations, [true])
        }

        func testRequestAccessibilityAccessOnlyUsesTheNativePromptWhenDenied() async {
            let permissions = AppShellTestPermissionController()
            permissions.accessibilityStatusValue = .denied

            let runtime = AppShellTestDictationRuntime()
            let coordinator = makeCoordinator(
                permissionController: permissions,
                dictationRuntime: runtime,
                registerSelectedHotkey: { _ in },
                appendDiagnostic: { _ in },
                appendDebug: { _ in },
                isDebugModeEnabled: { false }
            )

            coordinator.requestAccessibilityAccessFromSettings()

            try? await Task.sleep(nanoseconds: 100_000_000)
            XCTAssertEqual(runtime.promptAccessibilityTrustCallCount, 1)
            XCTAssertEqual(runtime.openAccessibilitySettingsCallCount, 0)
        }

        func testOpenAccessibilitySettingsDelegatesToRuntime() {
            let runtime = AppShellTestDictationRuntime()
            let coordinator = makeCoordinator(
                dictationRuntime: runtime,
                registerSelectedHotkey: { _ in },
                appendDiagnostic: { _ in },
                appendDebug: { _ in },
                isDebugModeEnabled: { false }
            )

            coordinator.openAccessibilitySettings()

            XCTAssertEqual(runtime.openAccessibilitySettingsCallCount, 1)
        }

        func testOpenMicrophoneSettingsDelegatesToRuntime() {
            let runtime = AppShellTestDictationRuntime()
            let coordinator = makeCoordinator(
                dictationRuntime: runtime,
                registerSelectedHotkey: { _ in },
                appendDiagnostic: { _ in },
                appendDebug: { _ in },
                isDebugModeEnabled: { false }
            )

            coordinator.openMicrophoneSettings()

            XCTAssertEqual(runtime.openMicrophoneSettingsCallCount, 1)
        }

        private func makeCoordinator(
            permissionController: PermissionControlling = AppShellTestPermissionController(),
            dictationRuntime: DictationRuntimeControlling = AppShellTestDictationRuntime(),
            registerSelectedHotkey: @escaping (Bool) -> Void,
            appendDiagnostic: @escaping (String) -> Void,
            appendDebug: @escaping (String) -> Void,
            isDebugModeEnabled: @escaping () -> Bool
        ) -> PermissionCoordinator {
            PermissionCoordinator(
                permissionController: permissionController,
                dictationRuntime: dictationRuntime,
                registerSelectedHotkey: registerSelectedHotkey,
                appendDiagnostic: appendDiagnostic,
                appendDebug: appendDebug,
                isDebugModeEnabled: isDebugModeEnabled
            )
        }
    }
#endif
