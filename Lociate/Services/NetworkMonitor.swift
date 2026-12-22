import Foundation
import Network

/// Monitors network connectivity using NWPathMonitor.
/// Observable for SwiftUI integration via @Environment.
@MainActor
@Observable
final class NetworkMonitor {
    private(set) var isConnected = true
    private(set) var connectionType: ConnectionType = .unknown

    @ObservationIgnored var connectionDidReturn: () -> Void = {}

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "app.lociate.ios.network-monitor")

    enum ConnectionType {
        case wifi
        case cellular
        case wiredEthernet
        case unknown
    }

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor [weak self] in
                self?.pathDidChange(to: path)
            }
        }
        monitor.start(queue: queue)
    }

    deinit {
        monitor.cancel()
    }

    private func pathDidChange(to path: NWPath) {
        let wasConnected = isConnected
        isConnected = path.status == .satisfied
        connectionType = resolveConnectionType(path)

        // US-195: an APNs token that arrived while offline is queued
        // locally; flush it on the connectivity edge so it is not lost
        // until the next foreground.
        if !wasConnected, isConnected {
            Task { await PushRegistrationService.shared.syncPendingToken() }
            connectionDidReturn()
        }
    }

    private func resolveConnectionType(_ path: NWPath) -> ConnectionType {
        if path.usesInterfaceType(.wifi) { return .wifi }
        if path.usesInterfaceType(.cellular) { return .cellular }
        if path.usesInterfaceType(.wiredEthernet) { return .wiredEthernet }
        return .unknown
    }
}
