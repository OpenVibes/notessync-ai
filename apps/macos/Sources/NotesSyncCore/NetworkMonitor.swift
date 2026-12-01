import Foundation
import Network

/// Calls `onRegained` each time connectivity comes back after a gap (NWPathMonitor).
final class NetworkMonitor: @unchecked Sendable {
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "notessync.network")
    private var wasSatisfied: Bool?

    init(onChange: @escaping @Sendable (Bool) -> Void) {
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let ok = path.status == .satisfied
            let previous = self.wasSatisfied
            self.wasSatisfied = ok
            // Only the offline -> online transition counts.
            if ok, previous == false { onChange(true) }
        }
        monitor.start(queue: queue)
    }

    func cancel() { monitor.cancel() }
}
