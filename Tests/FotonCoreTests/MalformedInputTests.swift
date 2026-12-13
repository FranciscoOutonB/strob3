import Foundation
import Testing
@testable import FotonCore

/// Input from the network, a DJ's USB or a downloaded file must never crash the console mid-show.
@Suite struct MalformedInputTests {
    // MARK: OSC

    @Test func oscNonFiniteNumbersAreIgnored() {
        for bad: OSCArgument in [.float(.nan), .float(.infinity), .float(-.infinity), .string("nan"), .string("inf")] {
            #expect(bad.number == nil)
            #expect(OSC.action(for: OSCMessage("/foton/master", [bad])) == nil)
            #expect(OSC.action(for: OSCMessage("/foton/bpm", [bad])) == nil)
            #expect(OSC.action(for: OSCMessage("/foton/speed", [bad])) == nil)
        }
    }

    @Test func oscHugeNumbersDontTrap() {
        // Each of these used to reach Int(_:) with a value beyond Int's range.
        for address in ["/foton/strobe", "/foton/chase", "/foton/goto", "/foton/storepreset", "/foton/master"] {
            _ = OSC.action(for: OSCMessage(address, [.float(1e30), .float(-1e30)]))
            _ = OSC.action(for: OSCMessage(address, [.string("1e300")]))
        }
        #expect(OSCArgument.float(1e30).number == OSCArgument.limit)
    }

    @Test func rendererTreatsNonFiniteAsDark() {
        for level in 0...2 {
            #expect(DMXRenderer.byte(of: .nan, level: level) == 0)
            #expect(DMXRenderer.byte(of: .infinity, level: level) == 0)
        }
        #expect(DMXRenderer.byte(of: 1, level: 0) == 255)
    }

    @Test func runnerIgnoresNonFiniteTempo() {
        let runner = ShowRunner(show: Show())
        let before = runner.show.bpm
        runner.setBPM(.nan)
        runner.followTempo(.infinity)
        #expect(runner.show.bpm == before)
    }

    // MARK: dbserver

    private func read(_ bytes: [UInt8]) throws -> DBMessage {
        var bytes = bytes
        return try DBMessage.read { n in
            guard bytes.count >= n else { throw DBServerError.connection("eof") }
            defer { bytes.removeFirst(n) }
            return Array(bytes.prefix(n))
        }
    }

    @Test func dbserverRefusesHugeLengths() {
        let header = DBField.number4(DBMessage.magic).encoded() + DBField.number4(1).encoded()
            + DBField.number2(0x4000).encoded() + DBField.number1(1).encoded()
        // A blob claiming 4 GB must be refused before anything is allocated.
        let blob = header + [0x14, 0xFF, 0xFF, 0xFF, 0xFF]
        #expect(throws: DBServerError.self) { try read(blob) }
        let string = header + [0x26, 0x7F, 0xFF, 0xFF, 0xFF]
        #expect(throws: DBServerError.self) { try read(string) }
    }

    @Test func untrustedCountsAreBounded() {
        var pwv5 = Array("PWV5".utf8) + [0, 0, 0, 0x18] + [UInt8](repeating: 0, count: 16)
        pwv5[0x10...0x13] = [0xFF, 0xFF, 0xFF, 0xFF]
        #expect(DBParse.colorWaveform(pwv5).isEmpty)
        var pqtz = Array("PQTZ".utf8) + [0, 0, 0, 24] + [UInt8](repeating: 0, count: 16)
        pqtz[20...23] = [0xFF, 0xFF, 0xFF, 0xFF]
        #expect(ANLZ.beatGrid(pqtz).isEmpty)
        #expect(DBParse.cues(extended: [1, 2, 3], count: -5).isEmpty)
    }

    // MARK: Files

    @Test func songStructureWithZeroLengthField() {
        // PSSI whose length field says 0: used to slice 0x12..<0 and trap.
        var tag = Array("PSSI".utf8) + [UInt8](repeating: 0, count: 0x40)
        tag[4...7] = [0, 0, 0, 0x20]   // header length
        tag[0x0C...0x0F] = [0, 0, 0, 0x18] // entry size
        tag[0x10...0x11] = [0, 1]      // one entry
        #expect(SongStructure.parse(tag, beatGrid: []) == nil)
    }

    @Test func pdbWithAbsurdPageSize() {
        var b = [UInt8](repeating: 0, count: 64)
        b[4...7] = [0xFF, 0xFF, 0xFF, 0xFF] // page size (little endian u32)
        b[8] = 1
        #expect(throws: (any Error).self) { try RekordboxPDB(data: Data(b)) }
        #expect(RekordboxPDB.rows(b, pageSize: 4096, first: Int.max / 2, last: 0).isEmpty)
    }

    @Test func zipBombIsRefused() {
        #expect(ZipArchive.inflate([0x03, 0x00], size: ZipArchive.maxEntrySize + 1) == nil)
    }

    @Test func gdtfWithBrokenOffsets() throws {
        let xml = """
        <GDTF><FixtureType Name="Bad" Manufacturer="X"><DMXModes><DMXMode Name="M" Geometry="Body"><DMXChannels>
        <DMXChannel Offset="0" Geometry="Body"><LogicalChannel Attribute="Dimmer"/></DMXChannel>
        <DMXChannel Offset="-3" Geometry="Body"><LogicalChannel Attribute="Pan"/></DMXChannel>
        <DMXChannel Offset="1,2,3,4,5,6,7,8,9" Geometry="Body"><LogicalChannel Attribute="Tilt"/></DMXChannel>
        <DMXChannel Offset="99999" Geometry="Body"><LogicalChannel Attribute="Zoom"/></DMXChannel>
        </DMXChannels></DMXMode></DMXModes></FixtureType></GDTF>
        """
        // Must not trap; whatever survives stays inside one universe.
        if let profile = try? GDTFImporter.parse(xml: Data(xml.utf8)) {
            for mode in profile.modes { #expect(mode.channels.count <= 512) }
        }
    }

    @Test func nextFreeAddressWithOutOfRangeFixture() {
        var show = Show()
        show.fixtures = [Fixture(name: "Fuera", profile: BuiltInLibrary.dimmer, address: 600),
                         Fixture(name: "Cero", profile: BuiltInLibrary.dimmer, address: 0)]
        #expect(show.nextFreeAddress(universe: 1, footprint: 1) == 1)
    }

    // MARK: Fuzz

    /// Random and truncated bytes through every parser that reads the network or a USB stick.
    @Test func randomBytesDontCrashParsers() throws {
        var rng = SplitMix(seed: 0x5742_0B33)
        let seeds: [[UInt8]] = [Array("Qspt1WmJOL".utf8), Array("PSSI".utf8), Array("PQTZ".utf8), Array("PWV5".utf8),
                                Array("PMAI".utf8), Array("PCOB".utf8), Array("PCO2".utf8), Array("Art-Net\0".utf8),
                                [0x11, 0x87, 0x23, 0x49, 0xAE], Array("PK\u{3}\u{4}".utf8)]
        for i in 0..<3000 {
            var b = seeds[i % seeds.count]
            b += (0..<Int(rng.next() % 600)).map { _ in UInt8(truncatingIfNeeded: rng.next()) }
            _ = DJLink.parse(b)
            _ = DJLink.parseControl(b)
            _ = DJLink.parseChannelsOnAir(b)
            _ = OSC.parse(b).map(OSC.action(for:))
            _ = ArtNetPoll.parseReply(b)
            _ = RDMMessage.parse(b)
            _ = ArtRDM.parseTodData(b)
            _ = ArtRDM.parseRdmPacket(b)
            _ = ANLZ.sections(b)
            _ = ANLZ.path(b)
            _ = ANLZ.beatGrid(b)
            _ = ANLZ.cues(pcob: b)
            _ = ANLZ.cues(pco2: b)
            _ = ANLZ.preview(b)
            _ = ANLZ.detail(b)
            _ = SongStructure.parse(b, beatGrid: [])
            _ = DBParse.beatGrid(b)
            _ = DBParse.cues(original: b)
            _ = DBParse.cues(extended: b, count: Int(rng.next() % 64))
            _ = DBParse.colorWaveform(b)
            _ = DBParse.waveformPreview(b)
            _ = DBParse.waveformDetail(b)
            _ = try? RekordboxPDB(data: Data(b))
            _ = ZipArchive(Data(b))?.read("description.xml")
            _ = try? read(b)
        }
    }
}

/// Deterministic generator so a failure reproduces.
private struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE5_E9B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
