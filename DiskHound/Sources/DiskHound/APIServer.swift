import Foundation
import AppKit
import Network

enum NetFacts {
    static func ipv4(of iface: String) -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }
        for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let a = p.pointee
            guard String(cString: a.ifa_name) == iface, let sa = a.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            return String(cString: host)
        }
        return nil
    }
    static var lanIP: String { ipv4(of: "en0") ?? ipv4(of: "en1") ?? ipv4(of: "en2") ?? "" }
}

/// LAN JSON API for the DiskHound iPhone companion. Advertised over Bonjour as
/// `_diskhound._tcp` with the Mac's LAN IP + port in the TXT record. Pairing:
/// the phone POSTs the 6-digit code shown in Settings and receives the bearer token.
/// Codes are accepted only while Settings is open; five wrong ones replace the code
/// and lock pairing, for twice as long each time.
@MainActor
@Observable
final class APIServer {
    static let shared = APIServer()

    private var listener: NWListener?
    private(set) var port: UInt16 = 0
    private(set) var token = ""
    private(set) var pairCode = ""
    private(set) var pairCodeIssued = Date.distantPast
    private var pairingOpen: Bool { Nav.shared.page == .settings && NSApp.windows.contains { $0.canBecomeMain && $0.isVisible } }
    private(set) var pairLockedUntil = Date.distantPast
    private var pairMisses = 0
    private var pairLocks = 0
    private(set) var requests = 0
    private(set) var lastClient = "—"
    private(set) var lastClientAt: Double = 0
    static let serviceType = "_diskhound._tcp"

    private var tokenURL: URL { Database.supportDir.appendingPathComponent("api-token.txt") }

    func start() {
        guard listener == nil else { return }
        token = (try? String(contentsOf: tokenURL, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if token.isEmpty {
            token = (UUID().uuidString + UUID().uuidString).replacingOccurrences(of: "-", with: "").lowercased()
            try? token.write(to: tokenURL, atomically: true, encoding: .utf8)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tokenURL.path)
        }
        rotatePairCode()
        for p in UInt16(47950)...UInt16(47959) {
            do {
                let params = NWParameters.tcp
                params.allowLocalEndpointReuse = true
                // Accept over AWDL too: some routers isolate Wi-Fi clients, so the
                // phone often can't reach our LAN IP but can reach us peer-to-peer.
                params.includePeerToPeer = true
                let l = try NWListener(using: params, on: NWEndpoint.Port(rawValue: p)!)
                l.newConnectionHandler = { [weak self] c in self?.handle(c) }
                l.stateUpdateHandler = { s in if case .failed(let e) = s { NSLog("[DiskHound] listener failed \(e)") } }
                port = p
                listener = l
                advertise()
                l.start(queue: .global(qos: .utility))
                NSLog("[DiskHound] API on :\(p)")
                return
            } catch { continue }
        }
    }

    func advertise() {
        guard let l = listener else { return }
        var txt = NWTXTRecord()
        txt["ip"] = NetFacts.lanIP
        txt["port"] = "\(port)"
        txt["v"] = "1"
        l.service = NWListener.Service(name: Host.current().localizedName ?? "DiskHound", type: Self.serviceType, txtRecord: txt)
    }

    func rotatePairCode() {
        pairCode = String(format: "%06d", Int.random(in: 0...999_999))
        pairCodeIssued = Date()
    }

    func housekeeping() {
        if Date().timeIntervalSince(pairCodeIssued) > 600 { rotatePairCode() }
    }

    // MARK: - HTTP

    nonisolated private func handle(_ c: NWConnection) {
        c.start(queue: .global(qos: .utility))
        receive(c, Data())
    }

    nonisolated private func receive(_ c: NWConnection, _ acc: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, done, err in
            var buf = acc
            if let data { buf.append(data) }
            if err != nil { c.cancel(); return }
            guard let sep = buf.range(of: Data("\r\n\r\n".utf8)) else {
                if done || buf.count > 1_000_000 { c.cancel() } else { self.receive(c, buf) }
                return
            }
            let head = String(data: buf[..<sep.lowerBound], encoding: .utf8) ?? ""
            let lines = head.components(separatedBy: "\r\n")
            var headers: [String: String] = [:]
            for l in lines.dropFirst() {
                if let i = l.firstIndex(of: ":") { headers[l[..<i].lowercased()] = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces) }
            }
            let len = Int(headers["content-length"] ?? "0") ?? 0
            let body = buf[sep.upperBound...]
            if body.count < len && !done { self.receive(c, buf); return }
            let rl = lines.first?.split(separator: " ") ?? []
            let method = rl.first.map(String.init) ?? "GET"
            let target = rl.count > 1 ? String(rl[1]) : "/"
            let bodyData = Data(body.prefix(len))
            Task { @MainActor in
                let (status, payload) = await self.route(method: method, target: target, headers: headers, body: bodyData)
                let resp = "HTTP/1.1 \(status) \(status == 200 ? "OK" : "ERR")\r\nContent-Type: application/json\r\nContent-Length: \(payload.count)\r\nConnection: close\r\n\r\n"
                var out = Data(resp.utf8); out.append(payload)
                c.send(content: out, completion: .contentProcessed { _ in c.cancel() })
            }
        }
    }

    private func json(_ v: some Encodable) -> (Int, Data) { (200, (try? JSONEncoder().encode(v)) ?? Data("{}".utf8)) }
    private func err(_ code: Int, _ msg: String) -> (Int, Data) { (code, Data("{\"error\":\"\(msg)\"}".utf8)) }

    /// Runs a DB read off the main actor.
    private func bg<T: Encodable & Sendable>(_ work: @escaping @Sendable () -> T) async -> (Int, Data) {
        let v = await Task.detached(priority: .userInitiated) { work() }.value
        return json(v)
    }

    private func route(method: String, target: String, headers: [String: String], body: Data) async -> (Int, Data) {
        requests += 1
        let comps = URLComponents(string: "http://x" + target)
        let path = comps?.path ?? "/"
        let q = Dictionary((comps?.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
        let bodyJSON = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]

        if path == "/v1/ping" { return json(["ok": "diskhound", "name": Host.current().localizedName ?? "Mac"]) }
        if path == "/v1/pair" && method == "POST" {
            guard pairingOpen else { return err(409, "open Settings in DiskHound on the Mac") }
            guard Date() >= pairLockedUntil else { return err(429, "too many wrong codes") }
            guard bodyJSON["code"] as? String == pairCode else {
                pairMisses += 1
                if pairMisses >= 5 {
                    pairMisses = 0
                    pairLockedUntil = Date().addingTimeInterval(min(60 * pow(2, Double(pairLocks)), 3600))
                    pairLocks += 1
                    rotatePairCode()
                    Monitor.shared.feed("pairing locked after 5 wrong codes", 3)
                }
                return err(403, "bad code")
            }
            pairMisses = 0; pairLocks = 0
            rotatePairCode()
            Monitor.shared.feed("paired \(bodyJSON["name"] as? String ?? "iPhone")", 1)
            return json(["token": token, "name": Host.current().localizedName ?? "Mac"])
        }
        let auth = headers["authorization"]?.replacingOccurrences(of: "Bearer ", with: "") ?? q["token"] ?? ""
        guard auth == token else { return err(401, "unauthorized") }
        lastClient = headers["x-client"] ?? "iPhone"
        lastClientAt = Date().timeIntervalSince1970

        let m = Monitor.shared
        let now = Date().timeIntervalSince1970
        let vol = q["vol"].flatMap { $0.isEmpty ? nil : $0 }
        switch path {
        case "/v1/status":
            return json(m.snapshot())
        case "/v1/volume/history":
            let hours = Double(q["hours"] ?? "24") ?? 24
            let buckets = Int(q["buckets"] ?? "200") ?? 200
            let ids = vol.map { [$0] } ?? m.volumes.map(\.id)
            return await bg { ids.flatMap { Database.shared.volumeSeries(vol: $0, from: now - hours * 3600, to: now, buckets: buckets) } }
        case "/v1/daily":
            let days = Int(q["days"] ?? "30") ?? 30
            return await bg { Database.shared.days(vol: vol, count: days) }
        case "/v1/files/top":
            let cat = q["category"].flatMap { $0.isEmpty ? nil : $0 }
            return await bg { Database.shared.topFiles(vol: vol, category: cat, limit: Int(q["limit"] ?? "100") ?? 100) }
        case "/v1/files/growing":
            let hours = Double(q["hours"] ?? "24") ?? 24
            return await bg { Database.shared.growingFiles(vol: vol, since: now - hours * 3600, limit: 100, minGrowth: 1_000_000) }
        case "/v1/files/new":
            let days = Double(q["days"] ?? "7") ?? 7
            return await bg { Database.shared.newFiles(since: now - days * 86400, limit: 150, minSize: 100_000_000) }
        case "/v1/files/history":
            let p = q["path"] ?? ""
            return await bg { Database.shared.fileHistory(p).map { VolumePoint(ts: $0.ts, volume: "", used: $0.size, free: 0) } }
        case "/v1/hot":
            return json(m.hot)
        case "/v1/folders":
            let v = vol ?? "internal"
            let parent = q["parent"] ?? ""
            return await bg {
                if parent.isEmpty, let r = Database.shared.dirRoot(vol: v) { return [r] + Database.shared.dirChildren(vol: v, parent: r.path) }
                return Database.shared.dirChildren(vol: v, parent: parent)
            }
        case "/v1/folders/growing":
            let days = Int(q["days"] ?? "7") ?? 7
            return await bg { Database.shared.growingDirs(vol: vol, days: days, limit: 50) }
        case "/v1/categories":
            return await bg { Database.shared.categories(vol: vol) }
        case "/v1/events":
            let days = Double(q["days"] ?? "14") ?? 14
            return await bg { Database.shared.events(since: now - days * 86400, limit: 500) }
        case "/v1/scan/run":
            for v in m.volumes where vol == nil || v.id == vol { m.enqueueScan(v.id) }
            return json(["ok": true])
        case "/v1/report":
            let r = m.buildReport()
            return json(["title": r.title, "body": r.body, "lines": r.lines.joined(separator: "\n")])
        case "/v1/push/register":
            guard let t = bodyJSON["token"] as? String else { return err(400, "token required") }
            Notifier.shared.register(token: t, name: bodyJSON["name"] as? String ?? lastClient)
            return json(["ok": true])
        case "/v1/push/test":
            Notifier.shared.sendTest()
            return json(["ok": true])
        default:
            return err(404, "not found")
        }
    }
}
