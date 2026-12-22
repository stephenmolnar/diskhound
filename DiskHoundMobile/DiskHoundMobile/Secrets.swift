import Foundation

// DiskHoundMobile does not consume any vault-stored credentials.
// The pairing token is issued by the Mac at pair time and kept in UserDefaults.
enum Secrets {
    static func bootstrap() {}
}
