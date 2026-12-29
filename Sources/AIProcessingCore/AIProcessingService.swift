import Foundation

public protocol AITextProcessingProviding: Sendable {
    var providerID: String { get }
    var providerKind: AIProviderKind { get }
    func models() -> [AIModelDescriptor]
    func process(_ request: AIProcessingRequest, model: AIModelDescriptor) async throws -> String
}

public enum AIProcessingError: LocalizedError {
    case providerUnavailable(String)
    case modelUnavailable(String)
    case modelNotFound(String)
    case remoteHTTPStatus(Int)

    public var errorDescription: String? {
        switch self {
        case .providerUnavailable(let reason),
            .modelUnavailable(let reason):
            return reason
        case .modelNotFound(let modelID):
            return "AI model \(modelID) was not found."
        case .remoteHTTPStatus(let status):
            return "Remote AI provider request failed (HTTP \(status))."
        }
    }

    var isTransient: Bool {
        guard case .remoteHTTPStatus(let status) = self else { return false }
        return status == 408 || status == 429 || (500...599).contains(status)
    }

    var requiresConfigurationChange: Bool {
        guard case .remoteHTTPStatus(let status) = self else { return false }
        return [400, 401, 403, 404, 422].contains(status)
    }
}

public struct AIModelCatalog: Sendable {
    private let descriptors: [AIModelDescriptor]

    public init(descriptors: [AIModelDescriptor]) {
        self.descriptors = descriptors.sorted {
            $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
        }
    }

    public var allModels: [AIModelDescriptor] {
        descriptors
    }

    public var availableModels: [AIModelDescriptor] {
        descriptors.filter { $0.availability.isAvailable }
    }

    public var quickSettingsModels: [AIModelDescriptor] {
        descriptors.filter { $0.quickSettingsEligible && $0.availability.isAvailable }
    }

    public func model(id: String?) -> AIModelDescriptor? {
        guard let id else { return nil }
        return descriptors.first(where: { $0.id == id })
    }
}

public struct AIProcessingService: Sendable {
    private let providers: [String: any AITextProcessingProviding]
    private let outputValidator = AIProcessingOutputValidator()

    public init(providers: [any AITextProcessingProviding]? = nil) {
        let resolvedProviders = providers ?? Self.makeDefaultProviders()
        self.providers = Dictionary(
            uniqueKeysWithValues: resolvedProviders.map { ($0.providerID, $0) })
    }

    public func catalog() -> AIModelCatalog {
        AIModelCatalog(descriptors: providers.values.flatMap { $0.models() })
    }

    public func process(_ request: AIProcessingRequest) async -> AIProcessingOutcome {
        let trimmed = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .bypassed(
                text: request.text, reason: "AI processing skipped because the text is empty.")
        }

        let configuration = request.configuration
        guard configuration.enabled else {
            return .bypassed(text: request.text, reason: "AI processing is disabled.")
        }

        if request.stage == .live, !configuration.applyDuringLiveInsertion {
            return .bypassed(
                text: request.text, reason: "AI processing is disabled for live insertion.")
        }

        if request.stage == .final, !configuration.applyToFinalResult {
            return .bypassed(
                text: request.text, reason: "AI processing is disabled for final results.")
        }

        let catalog = catalog()
        guard let model = catalog.model(id: configuration.selectedModelID) else {
            return .bypassed(
                text: request.text,
                reason: "AI processing skipped because no usable model is selected.")
        }

        guard model.availability.isAvailable else {
            let reason =
                model.availability.reason ?? "The selected AI model is currently unavailable."
            return .bypassed(text: request.text, reason: reason)
        }

        if !configuration.requiresAIModelInvocation {
            return .bypassed(
                text: request.text,
                reason:
                    "AI processing skipped because no substantive revision tasks are active (e.g. all style, salutation, format, and cleanup intensity are neutral)."
            )
        }

        guard let provider = providers[model.providerID] else {
            return .failedFallback(
                text: request.text, modelID: model.id, reason: "AI provider is not configured.")
        }

        do {
            let processed = try await provider.process(request, model: model)
            let normalized = processed.trimmingCharacters(in: .whitespacesAndNewlines)
            if normalized.isEmpty {
                return .failedFallback(
                    text: request.text, modelID: model.id,
                    reason: "AI processing returned an empty result. Keeping the original text.")
            }
            if let validationFailure = outputValidator.validate(
                originalText: request.text, processedText: normalized)
            {
                return .failedFallback(
                    text: request.text, modelID: model.id, reason: validationFailure)
            }
            return .processed(text: normalized, modelID: model.id)
        } catch {
            let reason = "AI processing failed: \(error.localizedDescription). Keeping the original text."
            if let providerError = error as? AIProcessingError,
               case .remoteHTTPStatus(let status) = providerError {
                return .httpFailure(text: request.text, modelID: model.id, status: status)
            }
            if let urlError = error as? URLError,
               [.timedOut, .cannotConnectToHost, .networkConnectionLost, .notConnectedToInternet].contains(urlError.code) {
                return .retryableFallback(text: request.text, modelID: model.id, reason: reason)
            }
            return .failedFallback(
                text: request.text,
                modelID: model.id,
                reason: reason
            )
        }
    }

    private static func makeDefaultProviders() -> [any AITextProcessingProviding] {
        let provider = AppleFoundationTextProcessor()
        return [provider]
    }
}
