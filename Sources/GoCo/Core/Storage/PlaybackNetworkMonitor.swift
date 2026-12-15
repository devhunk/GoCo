import Foundation
import Network

enum PlaybackNetworkKind: Equatable, Sendable {
    case wifi
    case cellular

    var title: String {
        switch self {
        case .wifi: return String(localized: "Wi-Fi")
        case .cellular: return String(localized: "蜂窝网络")
        }
    }
}

/// Network classification is deliberately separate from playback settings:
/// a network handoff changes the next track's target without publishing a
/// preference change that would interrupt the current stream.
@MainActor
final class PlaybackNetworkMonitor: ObservableObject {
    static let shared = PlaybackNetworkMonitor()

    @Published private(set) var kind: PlaybackNetworkKind = .wifi

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "com.iodevo.goco.playback-network")

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let kind: PlaybackNetworkKind = path.usesInterfaceType(.cellular) ? .cellular : .wifi
            Task { @MainActor in
                self?.kind = kind
            }
        }
        monitor.start(queue: queue)
    }

    deinit {
        monitor.cancel()
    }
}
