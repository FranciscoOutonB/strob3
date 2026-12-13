import Foundation

extension Show {
    /// The demo show: a truss of moving heads plus floor PARs, with markers, referenced presets and two cue lists.
    /// The Mac opens it on first launch, and the iPad runs it on its own until you bring a show of yours.
    public static func demo() -> Show {
        let wash = BuiltInLibrary.profiles.first { $0.name == "Cabeza móvil Wash RGBW" }!
        let spot = BuiltInLibrary.profiles.first { $0.name == "Cabeza móvil Spot" }!
        let par = BuiltInLibrary.profiles.first { $0.name == "PAR RGBW" }!
        var s = Show()
        s.add(wash, modeIndex: 0, count: 4, universe: 1, namePrefix: "Wash", spacing: 2.5, height: 6)
        s.add(spot, modeIndex: 0, count: 2, universe: 1, namePrefix: "Spot", spacing: 6, height: 6)
        s.add(par, modeIndex: 1, count: 6, universe: 2, namePrefix: "PAR", spacing: 1.8, height: 0)
        for i in s.fixtures.indices {
            if s.fixtures[i].profile.id == spot.id { s.fixtures[i].position.z = -2.5 }
            if s.fixtures[i].profile.id == par.id {
                s.fixtures[i].position.z = -3.8
                s.fixtures[i].rotation = Vec3(-20, 0, 180)
            }
        }
        let ids = { (profile: FixtureProfile) in s.fixtures.filter { $0.profile.id == profile.id }.map(\.id) }
        let washes = ids(wash), spots = ids(spot), pars = ids(par)

        let singer = Marker(name: "Cantante", hue: 0.55, spatial: SpatialSnapshot(center: Vec3(-2, 1.6, 1)))
        let guitar = Marker(name: "Guitarra", hue: 0.3, spatial: SpatialSnapshot(center: Vec3(2.5, 1.4, 0.5)))
        s.markers = [.main(), singer, guitar]

        s.groups = [
            FixtureGroup(name: "Wash", fixtureIDs: washes),
            FixtureGroup(name: "Spots", fixtureIDs: spots),
            FixtureGroup(name: "PAR piso", fixtureIDs: pars),
            FixtureGroup(name: "Cabezas", fixtureIDs: washes + spots),
        ]
        let wave = Phaser(name: "Ola PAR", fixtureIDs: pars, attribute: .dimmer, speed: 0.6, running: false)
        s.phasers = [
            wave,
            Phaser(name: "Arcoíris Wash", fixtureIDs: washes, attribute: .hue, running: false),
            Phaser(name: "Abanico tilt", fixtureIDs: washes, attribute: .tilt, size: 20, wings: 2, running: false),
        ]

        func color(_ r: Double, _ g: Double, _ b: Double, _ w: Double = 0) -> FixtureValues {
            var v = FixtureValues()
            v.values = [.red: r, .green: g, .blue: b, .white: w]
            return v
        }
        func dim(_ level: Double) -> FixtureValues {
            var v = FixtureValues()
            v.values[.intensity] = level
            return v
        }
        func follow(_ marker: UUID) -> FixtureValues {
            var v = FixtureValues()
            v.follow = .marker(marker)
            return v
        }
        func table(_ fixtures: [UUID], _ values: FixtureValues) -> [UUID: FixtureValues] {
            Dictionary(fixtures.map { ($0, values) }, uniquingKeysWith: { a, _ in a })
        }
        let red = Preset(name: "Rojo", feature: .color, values: table(washes + pars, color(1, 0.1, 0.05)))
        let blue = Preset(name: "Azul", feature: .color, values: table(washes + pars, color(0.1, 0.3, 1)))
        let cold = Preset(name: "Cian frío", feature: .color, values: table(washes + pars, color(0.3, 0.9, 1, 0.3)))
        let onTarget = Preset(name: "Al objetivo", feature: .position, values: table(washes + spots, follow(Marker.mainID)))
        let onSinger = Preset(name: "Al cantante", feature: .position, values: table(washes + spots, follow(singer.id)))
        s.presets = [red, blue, cold, onTarget, onSinger]

        func ref(_ preset: Preset) -> FixtureValues {
            var v = FixtureValues()
            v.presets[preset.feature] = preset.id
            return v
        }
        func layered(_ parts: FixtureValues..., mode: FixtureMode) -> FixtureValues {
            parts.reduce(into: FixtureValues()) { $0.merge($1, mode: mode) }
        }
        let modes = s.modes

        // Cue 1: everything up, washes alternating red/blue, heads on the main marker doing a figure eight.
        var open = Cue(name: "Abre", fade: 2)
        for (n, id) in washes.enumerated() {
            open.values[id] = layered(dim(0.9), ref(n % 2 == 0 ? red : blue), ref(onTarget), mode: modes[id]!)
        }
        for id in spots { open.values[id] = layered(dim(0.9), ref(onTarget), mode: modes[id]!) }
        for id in pars { open.values[id] = layered(dim(0.9), ref(blue), mode: modes[id]!) }
        open.order = washes + spots + pars
        open.markers = [Marker.mainID: SpatialSnapshot(center: Vec3(0, 1.2, 0), effect: .figureEight, radius: 3, speed: 0.2)]
        open.phasers = []

        // Cue 2: cold, PARs down with a wave; color fades slower and rolls across the washes.
        var cool = Cue(name: "Frío", fade: 2)
        for id in washes { cool.values[id] = ref(cold) }
        for id in pars { cool.values[id] = dim(0.25) }
        cool.order = washes + pars
        cool.spread = 1.5
        cool.featureTiming[.color] = CueTiming(fade: 4)
        cool.markers = [Marker.mainID: SpatialSnapshot(center: Vec3(0, 0, 1), effect: .circle, radius: 2, speed: 0.15)]
        cool.phasers = [wave.id]

        // Cue 3: only the spots, on the singer.
        var solo = Cue(name: "Cantante", fade: 4)
        for id in washes + pars { solo.values[id] = dim(0) }
        for id in spots { solo.values[id] = ref(onSinger) }
        solo.order = spots
        solo.phasers = []

        // A second executor for hits on top: PAR blinder (HTP with the main list).
        var blinder = Cue(name: "Blinder PAR", fade: 0)
        for id in pars { blinder.values[id] = layered(dim(1), color(1, 1, 1, 1), mode: modes[id]!) }

        s.cueLists = [CueList(name: "Principal", cues: [open, cool, solo]), CueList(name: "Golpes", cues: [blinder])]
        return s
    }

    /// A row of fixtures centered on x = 0, patched forward from `universe` (the Mac's «Añadir luminarias», automatic).
    private mutating func add(_ profile: FixtureProfile, modeIndex: Int, count: Int, universe: Int, namePrefix: String,
                              spacing: Double, height: Double) {
        let footprint = profile.modes[modeIndex].channels.count
        let slots = forwardPatch(footprints: [Int](repeating: footprint, count: count), from: universe)
        let startX = -Double(count - 1) * spacing / 2
        for n in 0..<count {
            var f = Fixture(name: "\(namePrefix) \(n + 1)", profile: profile, modeIndex: modeIndex,
                            universe: slots[n].universe, address: slots[n].address,
                            position: Vec3(startX + Double(n) * spacing, height, 0))
            f.number = nextFixtureNumber
            if height < 0.5 { f.rotation = Vec3(0, 0, 180) }
            fixtures.append(f)
        }
    }
}
