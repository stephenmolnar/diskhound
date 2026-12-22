import Foundation
import Network
import UIKit
import Observation

/// Finds the Mac over Bonjour (`_diskhound._tcp`, LAN IP + port in the TXT
/// record), pairs with the 6-digit code, then polls live status.
@MainActor
@Observable
final class Client {
    static let shared = Client()

    var host: String = UserDefaults.standard.string(forKey: "host") ?? ""
    var port: Int = UserDefaults.standard.integer(forKey: "port")
    var token = ""
    var macName: String = UserDefaults.standard.string(forKey: "macName") ?? ""
    var discovered: [(name: String, host: String, port: Int)] = []

    var snap: LiveSnapshot?
    var connected = false
    var lastOK: Date?
    var lastError = ""
    var events: [StorageEvent] = []
    var daily: [DayStat] = []
    var series: [VolumePoint] = []
    var topFiles: [FileEntry] = []
    var growing: [FileEntry] = []
    var newFiles: [FileEntry] = []
    var folders: [DirEntry] = []
    var pushToken = ""
    var pushRegistered = false
    var macReachLog: [(Date, Bool)] = []
    /// Which path last worked: "LAN" (router) or "Peer-to-peer" (direct AWDL, bypasses router isolation).
    var route = ""
    private var preferP2P = false

    private var browser: NWBrowser?
    private var pollTask: Task<Void, Never>?
    private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 4
        c.waitsForConnectivity = false
        return URLSession(configuration: c)
    }()

    var paired: Bool { !token.isEmpty && !macName.isEmpty }

    /// Builds installed by DiskHoundMobile/deploy.sh carry the Mac's API token,
    /// so the phone is paired the moment it launches — no code entry.
    private init() {
        // Tokens lived in UserDefaults before 1.1; move the pairing token to the Keychain.
        let d = UserDefaults.standard
        if let old = d.string(forKey: "token"), old.isEmpty || Keychain.save(old) { d.removeObject(forKey: "token") }
        d.removeObject(forKey: "pushToken")
        // The Keychain outlives an uninstall; a token without a Mac name is a leftover.
        token = macName.isEmpty ? "" : Keychain.load()
        guard token.isEmpty, !UserDefaults.standard.bool(forKey: "autoPairOff") else { return }
        let info = Bundle.main.infoDictionary ?? [:]
        let t = (info["DHPairToken"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        let n = (info["DHMacName"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        guard t.count >= 32, !t.hasPrefix("$("), !n.isEmpty, !n.hasPrefix("$(") else { return }
        token = t; macName = n; autoPaired = true
        save()
    }
    var autoPaired = UserDefaults.standard.bool(forKey: "autoPaired") { didSet { UserDefaults.standard.set(autoPaired, forKey: "autoPaired") } }

    /// Base URLs to try, best-known-working first.
    private func bases() -> [String] {
        var out: [String] = []
        if !host.isEmpty && port > 0 { out.append("http://\(host):\(port)") }
        if let p2p = PeerBridge.shared.baseURL { out.append(p2p) }
        return preferP2P ? out.reversed() : out
    }

    private func perform(_ path: String, _ build: (URL) -> URLRequest) async -> (Data, Int)? {
        for base in bases() {
            guard let url = URL(string: base + path) else { continue }
            if let (d, r) = try? await session.data(for: build(url)), let code = (r as? HTTPURLResponse)?.statusCode {
                preferP2P = base.contains("127.0.0.1")
                route = preferP2P ? "Peer-to-peer (AWDL)" : "LAN"
                return (d, code)
            }
        }
        return nil
    }

    func startDiscovery() {
        browser?.cancel()
        let params = NWParameters.tcp
        params.includePeerToPeer = true
        let b = NWBrowser(for: .bonjourWithTXTRecord(type: "_diskhound._tcp", domain: nil), using: params)
        b.browseResultsChangedHandler = { results, _ in
            var found: [(String, String, Int)] = []
            for r in results {
                guard case let .service(name, _, _, _) = r.endpoint else { continue }
                var ip = "", port = 47950
                if case let .bonjour(txt) = r.metadata { ip = txt["ip"] ?? ""; port = Int(txt["port"] ?? "") ?? 47950 }
                if !found.contains(where: { $0.0 == name }) { found.append((name, ip, port)) }
            }
            Task { @MainActor in
                self.discovered = found.map { (name: $0.0, host: $0.1, port: $0.2) }
                // Auto-paired build: if the Mac was renamed, follow the only DiskHound on the network.
                if self.paired, !found.contains(where: { $0.0 == self.macName }), found.count == 1 {
                    self.macName = found[0].0; self.save()
                }
                // Follow the Mac if its LAN IP changed (DHCP) — same name, new address.
                if !self.macName.isEmpty { PeerBridge.shared.start(serviceName: self.macName) }
                if self.paired, let m = found.first(where: { $0.0 == self.macName }), !m.1.isEmpty, m.1 != self.host || m.2 != self.port {
                    self.host = m.1; self.port = m.2; self.save()
                }
            }
        }
        b.start(queue: .main)
        browser = b
    }

    func save() {
        let d = UserDefaults.standard
        d.set(host, forKey: "host"); d.set(port, forKey: "port"); d.set(macName, forKey: "macName")
        Keychain.save(token)
    }

    func unpair() {
        token = ""; host = ""; port = 0; macName = ""; snap = nil; connected = false; route = ""; autoPaired = false; save()
        UserDefaults.standard.set(true, forKey: "autoPairOff")
    }

    func pair(host: String, port: Int, name: String, code: String) async -> String? {
        self.host = host; self.port = port; self.macName = name
        PeerBridge.shared.start(serviceName: name)
        for _ in 0..<20 where PeerBridge.shared.baseURL == nil { try? await Task.sleep(nanoseconds: 100_000_000) }
        let body = try? JSONSerialization.data(withJSONObject: ["code": code, "name": UIDevice.current.name])
        guard let (data, status) = await perform("/v1/pair", { url in
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = body
            return req
        }) else { return "Can't reach the Mac over the LAN or peer-to-peer. Make sure Wi-Fi and Bluetooth are on." }
        guard status == 200, let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let t = j["token"] as? String else {
            switch status {
            case 409: return "Open Settings in DiskHound on the Mac, then try again."
            case 429: return "Too many wrong codes. The Mac's Settings page shows when to try again."
            default: return "Wrong code — check the Mac's Settings page."
            }
        }
        self.token = t
        UserDefaults.standard.set(false, forKey: "autoPairOff")
        save()
        await registerPush()
        await refreshAll()
        return nil
    }

    // MARK: requests

    private func get<T: Decodable>(_ path: String, _ type: T.Type) async -> T? {
        guard paired else { return nil }
        let tok = token, me = UIDevice.current.name
        guard let (data, status) = await perform(path, { url in
            var req = URLRequest(url: url)
            req.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
            req.setValue(me, forHTTPHeaderField: "X-Client")
            return req
        }) else { lastError = "Mac unreachable (LAN and peer-to-peer)"; return nil }
        if status == 401 {
            // Token no longer valid (Mac reset its token): drop to the pairing screen.
            lastError = "The Mac no longer accepts this phone — pair again"
            token = ""; autoPaired = false; save()
            return nil
        }
        guard status == 200 else { lastError = "HTTP \(status)"; return nil }
        do { return try JSONDecoder().decode(T.self, from: data) } catch { lastError = error.localizedDescription; return nil }
    }

    func download(_ path: String, name: String) async -> URL? {
        let full = path + (path.contains("?") ? "&" : "?") + "token=\(token)"
        guard let (data, status) = await perform(full, { URLRequest(url: $0) }), status == 200 else { return nil }
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try? data.write(to: dest)
        return dest
    }

    func startPolling() {
        pollTask?.cancel()
        pollTask = Task {
            var n = 0
            while !Task.isCancelled {
                await pollStatus()
                if n % 15 == 0 { await refreshAll() }
                n += 1
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    func stopPolling() { pollTask?.cancel() }

    func pollStatus() async {
        if let s = await get("/v1/status", LiveSnapshot.self) {
            snap = s; connected = true; lastOK = Date()
            macReachLog.append((Date(), true))
        } else if paired {
            connected = false
            macReachLog.append((Date(), false))
        }
        if macReachLog.count > 300 { macReachLog.removeFirst(macReachLog.count - 300) }
    }

    func refreshAll() async {
        async let e = get("/v1/events?days=30", [StorageEvent].self)
        async let d = get("/v1/daily?days=60", [DayStat].self)
        async let t = get("/v1/files/top?limit=100", [FileEntry].self)
        async let g = get("/v1/files/growing?hours=\(growHours)", [FileEntry].self)
        async let n = get("/v1/files/new?days=7", [FileEntry].self)
        async let f = get("/v1/folders/growing?days=7", [DirEntry].self)
        let res = await (e, d, t, g, n, f)
        if let v = res.0 { events = v }
        if let v = res.1 { daily = v }
        if let v = res.2 { topFiles = v }
        if let v = res.3 { growing = v }
        if let v = res.4 { newFiles = v }
        if let v = res.5 { folders = v }
        await loadSeries()
    }

    var historyHours: Double = 168 { didSet { Task { await loadSeries() } } }
    var historyVolume: String = "internal" { didSet { Task { await loadSeries() } } }
    var growHours: Double = 24 {
        didSet { Task { if let g = await get("/v1/files/growing?hours=\(growHours)", [FileEntry].self) { growing = g } } }
    }

    func loadSeries() async {
        let v = historyVolume.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? historyVolume
        if let s = await get("/v1/volume/history?hours=\(historyHours)&buckets=160&vol=\(v)", [VolumePoint].self) { series = s }
    }

    func fileHistory(_ path: String) async -> [VolumePoint] {
        let p = path.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? path
        return await get("/v1/files/history?path=\(p)", [VolumePoint].self) ?? []
    }

    func scanAll() async { _ = await get("/v1/scan/run", [String: Bool].self) }

    func testPush() async { _ = await get("/v1/push/test", [String: Bool].self) }

    func registerPush() async {
        guard paired, !pushToken.isEmpty else { return }
        let tok = token
        let body = try? JSONSerialization.data(withJSONObject: ["token": pushToken, "name": UIDevice.current.name])
        if let (_, status) = await perform("/v1/push/register", { url in
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = body
            return req
        }), status == 200 { pushRegistered = true }
    }
}
