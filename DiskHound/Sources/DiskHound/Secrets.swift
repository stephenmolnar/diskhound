import Foundation
import Security
import Socket

// Push credentials come from Vault (https://github.com/stephenmolnar/vault) over
// its peer-verified Unix socket. Vault admits this app by code signature and
// returns only the keys its inventory grants. Nothing secret is stored here.
enum Secrets {
    static func bootstrap() {}

    static func apnsKeyP8() throws -> String { try read("apnsKeyP8") }
    static func apnsKeyId() throws -> String { try read("apnsKeyId") }
    static func apnsTeamId() throws -> String { try read("apnsTeamId") }

    struct VaultError: LocalizedError {
        let errorDescription: String?
        init(_ s: String) { errorDescription = s }
    }

    private static let lock = NSRecursiveLock()
    nonisolated(unsafe) private static var cache: [String: String] = [:]
    nonisolated(unsafe) private static var session: String?

    private static func read(_ key: String) throws -> String {
        lock.lock(); defer { lock.unlock() }
        if let v = cache[key] { return v }
        struct R: Decodable { let value: String }
        let v = try JSONDecoder().decode(R.self, from: call("get", ["key": key])).value
        cache[key] = v
        return v
    }

    private static func call(_ op: String, _ body: [String: String]) throws -> Data {
        lock.lock(); defer { lock.unlock() }
        let cfg = try config(), payload = try JSONEncoder().encode(body)
        func once() throws -> Socket.Wire.Response {
            if session == nil {
                let r = try Socket.SocketClient.send(.init(op: "enroll", request_id: UUID().uuidString, payload: Data("{}".utf8)), config: cfg)
                guard r.ok, let s = r.session else { throw VaultError("Vault refused DiskHound: \(r.error ?? "enroll failed")") }
                session = s
            }
            return try Socket.SocketClient.send(.init(op: op, request_id: UUID().uuidString, session: session, payload: payload), config: cfg)
        }
        var r = try once()
        if !r.ok, r.error_code == Socket.Wire.ErrorCode.sessionInvalid { session = nil; r = try once() }
        guard r.ok, let d = r.payload else { throw VaultError("Vault: \(r.error ?? op + " failed")") }
        return d
    }

    private static func config() throws -> SocketClientConfig {
        guard let team = ownTeamID else { throw VaultError("Vault needs a build signed with your Apple team (SIGN_IDENTITY in local.conf)") }
        let id = Bundle.main.object(forInfoDictionaryKey: "DHVaultBundleID") as? String ?? ""
        return SocketClientConfig(socketPath: "\(NSHomeDirectory())/Library/Application Support/Vault/secrets.sock",
                                  expectedServerBundleID: id, teamID: team)
    }

    /// Vault must be signed by the same team as this app.
    private static let ownTeamID: String? = {
        var code: SecCode?, stat: SecStaticCode?, info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &stat) == errSecSuccess, let stat,
              SecCodeCopySigningInformation(stat, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess else { return nil }
        return (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }()

    /// `DiskHound --add-apns-key AuthKey_XXXXXXXXXX.p8`: submits the key, its ID
    /// and the team ID to Vault, where they wait for approval in Vault.app.
    static func addAPNsKey(path: String) -> Int32 {
        do {
            let url = URL(fileURLWithPath: path), name = url.deletingPathExtension().lastPathComponent
            guard name.hasPrefix("AuthKey_"), name.count == 18 else { throw VaultError("expected Apple's file name, AuthKey_<10-character key ID>.p8") }
            let pem = try Data(contentsOf: url)
            guard String(decoding: pem, as: UTF8.self).contains("-----BEGIN PRIVATE KEY-----") else { throw VaultError("no private key in \(path)") }
            for (key, value) in [("apnsKeyP8", pem.base64EncodedString()), ("apnsKeyId", String(name.dropFirst(8))), ("apnsTeamId", ownTeamID ?? "")] {
                _ = try call("stage", ["suggested_key": key, "value": value, "kind": "apiKey", "issuer": "apple",
                                       "note": "Signs DiskHound's iPhone pushes.", "source": "DiskHound --add-apns-key"])
                print("submitted \(key)")
            }
            print("Open Vault.app and choose Save to Vault for each one.")
            return 0
        } catch {
            print("error: \(error.localizedDescription) (\(error))")
            return 1
        }
    }
}
