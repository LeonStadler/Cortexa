@testable import AppShellSupport

func makeJobPersistenceAdapter(for runtime: DictationRuntime) -> DictationJobPersistenceAdapter {
    DictationRuntimeFactory.makeJobPersistenceAdapter(runtime: runtime)
}
