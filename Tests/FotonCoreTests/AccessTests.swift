import Foundation
import Testing
@testable import FotonCore

/// Who may control the show: OSC approval, the design API token, the web control key.
@Suite struct AccessTests {
    @Test func newOSCDevicesWaitForApproval() {
        var access = OSCAccess()
        #expect(access.decide("192.168.1.50") == .pending)
        #expect(access.pending == ["192.168.1.50"])
        #expect(access.decide("192.168.1.50") == .pending)
        #expect(access.pending.count == 1)
        access.allow("192.168.1.50")
        #expect(access.decide("192.168.1.50") == .allow)
        #expect(access.pending.isEmpty)
        access.block("192.168.1.50")
        #expect(access.decide("192.168.1.50") == .deny)
        #expect(access.decide("127.0.0.1") == .allow)
    }

    @Test func pendingListIsBounded() {
        var access = OSCAccess()
        for i in 0..<100 { _ = access.decide("10.0.0.\(i)") }
        #expect(access.pending.count == OSCAccess.maxPending)
    }

    @Test func approvalCanBeTurnedOff() {
        var access = OSCAccess()
        access.requireApproval = false
        #expect(access.decide("10.1.2.3") == .allow)
        access.block("10.1.2.3")
        #expect(access.decide("10.1.2.3") == .deny)
    }

    @Test func savedAccessKeepsListsNotPending() throws {
        var access = OSCAccess()
        access.allow("10.0.0.2")
        _ = access.decide("10.0.0.9")
        let decoded = try JSONDecoder().decode(OSCAccess.self, from: JSONEncoder().encode(access))
        #expect(decoded.allowed == ["10.0.0.2"])
        #expect(decoded.pending.isEmpty)
    }

    @Test func designTokenIsPrivateAndStable() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("strob3-\(UUID())/design-token")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let token = try DesignToken.ensure(at: url)
        #expect(token.count == 64)
        #expect(try DesignToken.ensure(at: url) == token)
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        #expect(DesignToken.matches(token, token))
        #expect(!DesignToken.matches(nil, token))
        #expect(!DesignToken.matches(String(token.dropLast()) + "x", token))
    }

    @Test func webKeyTravelsToTheIPad() {
        var mac = RemoteStatus()
        mac.webPort = 8080
        mac.webKey = "abc23xyz89"
        var ipad = RemoteStatus()
        for m in mac.messages() { ipad.apply(m) }
        #expect(ipad.webKey == "abc23xyz89")
    }

    @Test func networkErrorsReadAsInstructions() {
        #expect(DMXOutput.describe(networkError: EHOSTUNREACH).contains(DMXOutput.localNetworkHint))
        #expect(DMXOutput.describe(networkError: ENETUNREACH).contains("No hay red"))
        #expect(DMXOutput.describe(networkError: EINVAL).contains("IP"))
    }
}
