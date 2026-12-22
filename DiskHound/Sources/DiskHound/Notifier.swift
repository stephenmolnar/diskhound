import Foundation
import CryptoKit
import UserNotifications

/// Local macOS banners + APNs pushes to paired iPhones (token-based .p8 auth,
/// key from Vault). Pushes that fail to reach Apple
/// are queued and retried on the next post.
@MainActor
final class Notifier {
    static let shared = Notifier()

    // deploy.sh writes this Info.plist key from local.conf.
    let topic = Bundle.main.object(forInfoDictionaryKey: "DHAPNsTopic") as? String ?? ""
    private(set) var keyStatus = "not checked"
    private(set) var keyAvailable = false
    var host: String { Prefs.bool("apns.production", false) ? "api.push.apple.com" : "api.sandbox.push.apple.com" }

    private(set) var tokens: [String: String] = [:]   // token -> device name
    private var queue: [[String: Any]] = []
    private var cachedJWT: (String, Date)?
    private(set) var lastStatus: [String: Int] = [:]
    private(set) var lastError: String?
    private(set) var sentCount = 0
    var log: [(Date, String)] = []

    private var tokensURL: URL { Database.supportDir.appendingPathComponent("push-tokens.json") }

    private init() {
        if let d = try? Data(contentsOf: tokensURL), let t = try? JSONDecoder().decode([String: String].self, from: d) { tokens = t }
    }

    func requestLocalPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    func register(token: String, name: String) {
        let t = token.lowercased()
        guard t.count >= 32, t.allSatisfy(\.isHexDigit) else { return }
        tokens[t] = name
        try? JSONEncoder().encode(tokens).write(to: tokensURL, options: .atomic)
        append("registered \(name) …\(t.suffix(6))")
    }

    func unregister(token: String) {
        tokens.removeValue(forKey: token.lowercased())
        try? JSONEncoder().encode(tokens).write(to: tokensURL, options: .atomic)
    }

    private func append(_ s: String) {
        log.insert((Date(), s), at: 0)
        NSLog("[DiskHound] push: \(s)")
        if log.count > 100 { log.removeLast() }
    }

    func postLocalOnly(title: String, body: String) {
        guard !Demo.on, Prefs.bool("notifyLocal", true) else { return }
        let c = UNMutableNotificationContent()
        c.title = title; c.body = body; c.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }

    /// Local banner + push to every paired phone.
    func post(kind: String, title: String, body: String, severity: Int, push: Bool = true) {
        postLocalOnly(title: title, body: body)
        guard push, Prefs.bool("notifyPush", true), !tokens.isEmpty else { return }
        let payload: [String: Any] = [
            "aps": ["alert": ["title": title, "body": body], "sound": severity >= 2 ? "default" : (Prefs.bool("pushSoundAll", true) ? "default" : ""),
                    "badge": 1, "thread-id": kind, "interruption-level": severity >= 2 ? "time-sensitive" : "active",
                    "relevance-score": Double(severity) / 2],
            "type": kind, "ts": Date().timeIntervalSince1970,
        ]
        send(payload, collapse: kind == "daily" || kind == "test" ? kind : nil)
        flushQueue()
    }

    func flushQueue() {
        guard !queue.isEmpty, (try? providerToken()) != nil else { return }
        let q = queue; queue.removeAll()
        for p in q.suffix(20) { send(p, collapse: nil, retry: false) }
    }

    func sendTest() { post(kind: "test", title: "DiskHound test", body: "Push delivery is working. The hound is on watch.", severity: 0) }

    private func send(_ payload: [String: Any], collapse: String?, retry: Bool = true) {
        let jwt: String
        do { jwt = try providerToken(); lastError = nil } catch {
            lastError = "\(error)"; append("push queued: \(error.localizedDescription)")
            queue.append(payload); queue = Array(queue.suffix(20)); return
        }
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return }
        let toks = Array(tokens.keys), apnsHost = host, topic = topic
        Task.detached {
            var statuses: [String: Int] = [:]
            for t in toks {
                guard let url = URL(string: "https://\(apnsHost)/3/device/\(t)") else { continue }
                var req = URLRequest(url: url)
                req.httpMethod = "POST"; req.httpBody = body
                req.setValue("bearer \(jwt)", forHTTPHeaderField: "authorization")
                req.setValue(topic, forHTTPHeaderField: "apns-topic")
                req.setValue("alert", forHTTPHeaderField: "apns-push-type")
                req.setValue("10", forHTTPHeaderField: "apns-priority")
                if let collapse { req.setValue(collapse, forHTTPHeaderField: "apns-collapse-id") }
                let code = ((try? await URLSession.shared.data(for: req))?.1 as? HTTPURLResponse)?.statusCode ?? -1
                statuses[t] = code
            }
            let s = statuses
            await MainActor.run {
                self.sentCount += 1
                for (t, c) in s {
                    self.lastStatus["…" + t.suffix(6)] = c
                    self.append("APNs \(c) → …\(t.suffix(6))")
                    if c == 410 || c == 400 { self.unregister(token: t) }
                    if c == -1 && retry, let p = try? JSONSerialization.jsonObject(with: body) as? [String: Any] { self.queue.append(p) }
                }
            }
        }
    }

    private func providerToken() throws -> String {
        if let c = cachedJWT, Date().timeIntervalSince(c.1) < 45 * 60 { return c.0 }
        let stored = try Secrets.apnsKeyP8(), keyID = try Secrets.apnsKeyId(), teamID = try Secrets.apnsTeamId()
        let raw = Data(base64Encoded: stored).map { String(decoding: $0, as: UTF8.self) } ?? stored
        guard let b = raw.range(of: "-----BEGIN PRIVATE KEY-----"), let e = raw.range(of: "-----END PRIVATE KEY-----"), b.upperBound <= e.lowerBound,
              let der = Data(base64Encoded: raw[b.upperBound..<e.lowerBound].split(whereSeparator: \.isWhitespace).joined()) else {
            throw Secrets.VaultError("apnsKeyP8 in Vault is not a .p8 private key")
        }
        let key = try P256.Signing.PrivateKey(derRepresentation: der)
        func b64u(_ d: Data) -> String {
            d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        }
        let h = b64u(try JSONSerialization.data(withJSONObject: ["alg": "ES256", "kid": keyID]))
        let c = b64u(try JSONSerialization.data(withJSONObject: ["iss": teamID, "iat": Int(Date().timeIntervalSince1970)]))
        let sig = try key.signature(for: Data("\(h).\(c)".utf8))
        let tok = "\(h).\(c).\(b64u(sig.rawRepresentation))"
        cachedJWT = (tok, Date())
        return tok
    }

    func refreshKeyStatus() {
        guard !Demo.on else { return }
        do { _ = try providerToken(); keyAvailable = true; keyStatus = "from Vault (\(try Secrets.apnsKeyId()))" }
        catch { keyAvailable = false; keyStatus = error.localizedDescription }
    }
}
