import Foundation
import Network

/// Loopback TCP relay to the Mac's `_diskhound._tcp` Bonjour service with
/// peer-to-peer (AWDL) allowed. Some routers isolate Wi-Fi clients, so the
/// Mac's LAN IP is often unreachable from the phone, but a direct AWDL link
/// still works. Client dials http://127.0.0.1:47961 and every connection is
/// piped to the Mac over whichever path Network.framework can establish.
final class PeerBridge: @unchecked Sendable {
    static let shared = PeerBridge()
    static let port: UInt16 = 47961

    private let queue = DispatchQueue(label: "diskhound.peerbridge")
    private let lock = NSLock()
    private var listener: NWListener?
    private var ready = false
    private var serviceName: String?
    private(set) var lastPath = ""

    var baseURL: String? {
        lock.lock(); defer { lock.unlock() }
        guard ready, serviceName != nil else { return nil }
        return "http://127.0.0.1:\(Self.port)"
    }

    func start(serviceName name: String) {
        lock.lock()
        serviceName = name
        let running = listener != nil
        lock.unlock()
        guard !running, !name.isEmpty else { return }

        let params = NWParameters.tcp
        params.requiredInterfaceType = .loopback
        params.allowLocalEndpointReuse = true
        guard let l = try? NWListener(using: params, on: NWEndpoint.Port(rawValue: Self.port)!) else { return }
        l.stateUpdateHandler = { [weak self, weak l] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.lock.lock(); self.ready = true; self.lock.unlock()
            case .failed:
                l?.cancel(); self.reset()
            case .cancelled:
                self.reset()
            default: break
            }
        }
        l.newConnectionHandler = { [weak self] inbound in self?.relay(inbound) }
        lock.lock(); listener = l; lock.unlock()
        l.start(queue: queue)
    }

    private func reset() { lock.lock(); listener = nil; ready = false; lock.unlock() }

    private func relay(_ inbound: NWConnection) {
        lock.lock(); let name = serviceName; lock.unlock()
        guard let name else { inbound.cancel(); return }
        let params = NWParameters.tcp
        params.includePeerToPeer = true
        let outbound = NWConnection(to: .service(name: name, type: "_diskhound._tcp", domain: "local.", interface: nil), using: params)
        let close = { [weak inbound, weak outbound] in
            inbound?.stateUpdateHandler = nil
            outbound?.stateUpdateHandler = nil
            inbound?.cancel()
            outbound?.cancel()
        }
        let halves = HalfClose(onBothDone: close)
        outbound.stateUpdateHandler = { [weak self, weak outbound] state in
            switch state {
            case .ready:
                if let p = outbound?.currentPath { self?.lastPath = p.availableInterfaces.map(\.name).joined(separator: ",") }
            case .failed, .cancelled: close()
            default: break
            }
        }
        inbound.stateUpdateHandler = { state in
            if case .failed = state { close() }
            if case .cancelled = state { close() }
        }
        inbound.start(queue: queue)
        outbound.start(queue: queue)
        pipe(inbound, outbound, halves, close)
        pipe(outbound, inbound, halves, close)
    }

    private func pipe(_ src: NWConnection, _ dst: NWConnection, _ halves: HalfClose, _ close: @escaping () -> Void) {
        src.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            if let data, !data.isEmpty {
                dst.send(content: data, completion: .contentProcessed { if $0 != nil { close() } })
            }
            if isComplete || error != nil {
                dst.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in })
                if error != nil { close() } else { halves.finish() }
                return
            }
            self?.pipe(src, dst, halves, close)
        }
    }
}

private final class HalfClose: @unchecked Sendable {
    private let lock = NSLock()
    private var done = 0
    private let onBothDone: () -> Void
    init(onBothDone: @escaping () -> Void) { self.onBothDone = onBothDone }
    func finish() {
        lock.lock(); done += 1; let both = done == 2; lock.unlock()
        if both { onBothDone() }
    }
}
