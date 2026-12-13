import Foundation

/// Who may control the show over OSC. On a venue's network anyone can send UDP, so a device the operator
/// hasn't approved is heard (it shows up as pending) but nothing it sends runs, and it gets no feedback.
public struct OSCAccess: Codable, Equatable, Sendable {
    public enum Decision: Equatable, Sendable { case allow, pending, deny }

    /// Off: every device is allowed (the old behavior, for closed show networks).
    public var requireApproval = true
    public var allowed: Set<String> = []
    public var blocked: Set<String> = []
    /// Devices that sent something and wait for the operator. Not saved.
    public var pending: [String] = []

    /// Most devices kept pending at once; beyond that new ones are ignored (spoofed sources can't grow it).
    public static let maxPending = 8

    public init() {}

    /// Loopback is this Mac (Companion, R3NE, scripts): always allowed.
    public static func isLocal(_ ip: String) -> Bool { ip.hasPrefix("127.") || ip == "::1" }

    public mutating func decide(_ ip: String) -> Decision {
        if Self.isLocal(ip) || allowed.contains(ip) { return .allow }
        if blocked.contains(ip) { return .deny }
        if !requireApproval { return .allow }
        if !pending.contains(ip), pending.count < Self.maxPending { pending.append(ip) }
        return .pending
    }

    public mutating func allow(_ ip: String) {
        allowed.insert(ip)
        blocked.remove(ip)
        pending.removeAll { $0 == ip }
    }

    public mutating func block(_ ip: String) {
        blocked.insert(ip)
        allowed.remove(ip)
        pending.removeAll { $0 == ip }
    }

    public mutating func forget(_ ip: String) {
        allowed.remove(ip)
        blocked.remove(ip)
    }

    enum CodingKeys: String, CodingKey { case requireApproval, allowed, blocked }
}
