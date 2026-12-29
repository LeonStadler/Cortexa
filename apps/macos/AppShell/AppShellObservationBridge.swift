import Combine
import Foundation

@MainActor
final class AppShellObservationBridge {
    private let publishChange: @MainActor @Sendable () -> Void
    private var subscriptions = Set<AnyCancellable>()

    init(publishChange: @escaping @MainActor @Sendable () -> Void) {
        self.publishChange = publishChange
    }

    func observe(_ publisher: ObservableObjectPublisher) {
        let publishChange = self.publishChange
        let subscription = publisher.sink { _ in
            DispatchQueue.main.async(execute: publishChange)
        }
        subscriptions.insert(subscription)
    }
}
