import Combine
import Foundation

final class AppShellObservationBridge {
    private let publishChange: () -> Void
    private var subscriptions = Set<AnyCancellable>()

    init(publishChange: @escaping () -> Void) {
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
