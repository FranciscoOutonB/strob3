import Foundation
import Security

/// Shared secret between STROB3 and `foton-design`: a random token in a file only this user can read.
/// The design API runs on loopback, but other local processes (and pages in a browser) can reach loopback too;
/// the token limits it to tools that run as this user.
public enum DesignToken {
    public static var url: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Foton/design-token")
    }

    /// The current token, creating it (mode 0600) on first use.
    public static func ensure(at url: URL = url) throws -> String {
        if let existing = read(at: url) { return existing }
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw CocoaError(.fileWriteUnknown)
        }
        let token = bytes.map { String(format: "%02x", $0) }.joined()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: url.path, contents: Data(token.utf8), attributes: [.posixPermissions: 0o600])
        guard read(at: url) == token else { throw CocoaError(.fileWriteUnknown) }
        return token
    }

    public static func read(at url: URL = url) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let token = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return token.count >= 32 ? token : nil
    }

    /// Constant-time comparison, so the answer time doesn't leak how much of a guess was right.
    public static func matches(_ given: String?, _ expected: String) -> Bool {
        guard let given else { return false }
        let a = Array(given.utf8), b = Array(expected.utf8)
        guard a.count == b.count else { return false }
        return zip(a, b).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }
}
