import Foundation
import Testing
@testable import FotonCore
@testable import FotonOutput

struct LiveRecoveryTests {
    private final class Socket: DatagramOutput {
        var lastErrno: Int32 = 0
        var binds = true
        var writes = 0
        func bind(to name: String?) -> Bool { binds }
        func send(_ bytes: [UInt8], host: String, port: UInt16) -> Bool {
            writes += 1
            return lastErrno == 0 || lastErrno == ENOBUFS
        }
    }

    @Test func retryWithoutBlockingOtherOutputs() {
        var now = 0.0, opens = 0
        let socket = Socket()
        let output = DMXOutput(openSocket: {
            opens += 1
            return opens == 1 ? nil : socket
        }, uptime: { now })
        var settings = OutputSettings()
        settings.enabled = true
        settings.usbEnabled = true
        let frames = [1: [UInt8](repeating: 0, count: 512)]
        #expect(output.send(frames: frames, settings: settings) == .failed)
        #expect(output.lastError?.contains("USB") == true)
        settings.usbEnabled = false
        now = 0.9
        #expect(output.send(frames: frames, settings: settings) == .failed)
        #expect(opens == 1)
        now = 1
        socket.binds = false
        #expect(output.send(frames: frames, settings: settings) == .failed)
        #expect(opens == 2)
        socket.binds = true
        settings.interface = "otra"
        #expect(output.send(frames: frames, settings: settings) == .sent)
        #expect(opens == 3)
        #expect(output.lastError == nil)
    }

    @Test func socketLossReopensButCongestionDoesNot() {
        let first = Socket(), second = Socket()
        var opens = 0
        let output = DMXOutput(openSocket: {
            opens += 1
            return opens == 1 ? first : second
        }, uptime: { 0 })
        var settings = OutputSettings()
        settings.enabled = true
        settings.proto = .sACN
        let bytes = [UInt8](repeating: 0, count: 512)
        let frames = [1: bytes, 2: bytes]
        first.lastErrno = ENETDOWN
        #expect(output.send(frames: frames, settings: settings) == .failed)
        #expect(first.writes == 2)
        second.lastErrno = ENOBUFS
        #expect(output.send(frames: frames, settings: settings) == .dropped)
        second.lastErrno = 0
        #expect(output.send(frames: frames, settings: settings) == .sent)
        #expect(opens == 2)
        #expect(output.lastError == nil)
    }

    @Test func failedWritePreservesPreviousShowAndClearsWarningOnRetry() throws {
        let key = UUID().uuidString
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(key)
        let autosave = ShowAutosave(url: url, sourceKey: key)
        defer { autosave.remove() }
        var show = Show()
        autosave.schedule(show, source: url)
        autosave.waitForPendingWrites()
        let previous = try Data(contentsOf: url)
        show.bpm = .nan
        autosave.schedule(show, source: nil)
        autosave.waitForPendingWrites()
        #expect(autosave.lastError != nil)
        #expect(try Data(contentsOf: url) == previous)
        #expect(UserDefaults.standard.string(forKey: key) == url.path)
        show.bpm = 142
        autosave.schedule(show, source: nil)
        autosave.waitForPendingWrites()
        #expect(autosave.lastError == nil)
        #expect(try ShowFile.decode(Data(contentsOf: url)).bpm == 142)
    }

    @Test func failedRenameKeepsDestinationAndCleansTemporaryFile() throws {
        let key = UUID().uuidString
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(key)
        let url = dir.appendingPathComponent("occupied")
        let fm = FileManager.default
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let autosave = ShowAutosave(url: url, sourceKey: key)
        autosave.schedule(Show(), source: nil)
        autosave.waitForPendingWrites()
        #expect(autosave.lastError != nil)
        #expect(try fm.contentsOfDirectory(atPath: dir.path) == ["occupied"])
        #expect(try fm.contentsOfDirectory(atPath: url.path).isEmpty)
    }

    @Test func unreadableFileSurvivesNextShow() throws {
        let key = UUID().uuidString
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(key)
        let autosave = ShowAutosave(url: url, sourceKey: key)
        let bytes = Data("{".utf8)
        try bytes.write(to: url)
        let backup = autosave.preserveUnreadable()
        defer { try? FileManager.default.removeItem(at: backup) }
        #expect(backup != url)
        autosave.schedule(Show(), source: nil)
        autosave.waitForPendingWrites()
        autosave.remove()
        #expect(try Data(contentsOf: backup) == bytes)
    }
}
