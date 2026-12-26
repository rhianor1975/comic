import CommonCrypto
import Foundation

/// The optional password. Only a slow hash of it is stored, never the password.
struct PasswordLock: Codable, Equatable {
    var salt: Data
    var hash: Data
    /// What a signed-in browser holds. New with every password, which signs all other devices out.
    var ticket: String

    init(_ password: String) {
        salt = PasswordLock.random(16)
        hash = PasswordLock.stretch(password, salt)
        ticket = PasswordLock.random(32).map { String(format: "%02x", $0) }.joined()
    }

    func opens(with password: String) -> Bool { PasswordLock.same(PasswordLock.stretch(password, salt), hash) }

    func admits(_ r: Request) -> Bool {
        (r.headers["cookie"] ?? "").components(separatedBy: ";").contains {
            let c = $0.trimmingCharacters(in: .whitespaces)
            return c.hasPrefix("comics=") && PasswordLock.same(Data(c.dropFirst(7).utf8), Data(ticket.utf8))
        }
    }

    var cookie: String { "comics=\(ticket); Path=/; Max-Age=31536000; HttpOnly; SameSite=Lax" }

    private static func random(_ n: Int) -> Data {
        var g = SystemRandomNumberGenerator()
        return Data((0..<n).map { _ in UInt8.random(in: 0...255, using: &g) })
    }

    private static func stretch(_ password: String, _ salt: Data) -> Data {
        // The same accented letter can be typed as one character or two.
        let p = Array(password.precomposedStringWithCanonicalMapping.utf8).map { CChar(bitPattern: $0) }, s = [UInt8](salt)
        var out = [UInt8](repeating: 0, count: 32)
        let done = CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), p, p.count, s, s.count,
                                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 200_000, &out, out.count)
        precondition(done == Int32(kCCSuccess))
        return Data(out)
    }

    /// Takes the same time wherever the difference is.
    private static func same(_ a: Data, _ b: Data) -> Bool {
        a.count == b.count && zip(a, b).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }
}
