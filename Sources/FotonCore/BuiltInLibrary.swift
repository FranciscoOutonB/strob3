import Foundation

/// Generic profiles that ship with the app so you can patch without importing anything.
public enum BuiltInLibrary {
    public static let profiles: [FixtureProfile] = [dimmer, rgbPar, rgbwPar, movingSpot, movingWash, tiltBar12] + rigProfiles

    /// Generic motorized pixel bar: master dimmer and shutter, then 12 cells with their own tilt and RGBW
    /// (the layout of bars like the PXL Curve 12). Useful to design before having the real GDTF.
    public static let tiltBar12: FixtureProfile = {
        var channels = [ChannelDefinition(name: "Dimmer", kind: .intensity, defaultValue: 0),
                        ChannelDefinition(name: "Shutter", kind: .shutter, defaultValue: 255)]
        for n in 1...12 {
            channels += [
                ChannelDefinition(name: "Tilt \(n)", kind: .tilt, defaultValue: 128),
                ChannelDefinition(name: "Red \(n)", kind: .red), ChannelDefinition(name: "Green \(n)", kind: .green),
                ChannelDefinition(name: "Blue \(n)", kind: .blue), ChannelDefinition(name: "White \(n)", kind: .white),
            ]
        }
        return FixtureProfile(manufacturer: "Genérico", name: "Barra motorizada 12 celdas", panRange: 0, tiltRange: 180,
                              beamAngleMin: 5, beamAngleMax: 5, modes: [FixtureMode(name: "62ch", channels: channels)])
    }()

    static let dimmer = FixtureProfile(
        manufacturer: "Genérico", name: "Dimmer", beamAngleMin: 30, beamAngleMax: 30,
        modes: [
            FixtureMode(name: "8 bit", channels: [ChannelDefinition(name: "Dimmer", kind: .intensity)]),
            FixtureMode(name: "16 bit", channels: [
                ChannelDefinition(name: "Dimmer", kind: .intensity),
                ChannelDefinition(name: "Dimmer fine", kind: .intensity, fineLevel: 1),
            ]),
        ])

    static let rgbPar = FixtureProfile(
        manufacturer: "Genérico", name: "PAR RGB", beamAngleMin: 25, beamAngleMax: 25,
        modes: [
            FixtureMode(name: "3 ch", channels: [
                ChannelDefinition(name: "Rojo", kind: .red),
                ChannelDefinition(name: "Verde", kind: .green),
                ChannelDefinition(name: "Azul", kind: .blue),
            ]),
            FixtureMode(name: "5 ch", channels: [
                ChannelDefinition(name: "Dimmer", kind: .intensity),
                ChannelDefinition(name: "Rojo", kind: .red),
                ChannelDefinition(name: "Verde", kind: .green),
                ChannelDefinition(name: "Azul", kind: .blue),
                ChannelDefinition(name: "Strobe", kind: .shutter, ranges: [
                    ChannelRange(start: 0, end: 9, label: "Abierto"),
                    ChannelRange(start: 10, end: 255, label: "Strobe lento→rápido"),
                ]),
            ]),
        ])

    static let rgbwPar = FixtureProfile(
        manufacturer: "Genérico", name: "PAR RGBW", beamAngleMin: 25, beamAngleMax: 25,
        modes: [
            FixtureMode(name: "4 ch", channels: [
                ChannelDefinition(name: "Rojo", kind: .red),
                ChannelDefinition(name: "Verde", kind: .green),
                ChannelDefinition(name: "Azul", kind: .blue),
                ChannelDefinition(name: "Blanco", kind: .white),
            ]),
            FixtureMode(name: "6 ch", channels: [
                ChannelDefinition(name: "Dimmer", kind: .intensity),
                ChannelDefinition(name: "Rojo", kind: .red),
                ChannelDefinition(name: "Verde", kind: .green),
                ChannelDefinition(name: "Azul", kind: .blue),
                ChannelDefinition(name: "Blanco", kind: .white),
                ChannelDefinition(name: "Strobe", kind: .shutter),
            ]),
            FixtureMode(name: "7 ch", channels: [
                ChannelDefinition(name: "Dimmer", kind: .intensity),
                ChannelDefinition(name: "Rojo", kind: .red),
                ChannelDefinition(name: "Verde", kind: .green),
                ChannelDefinition(name: "Azul", kind: .blue),
                ChannelDefinition(name: "Blanco", kind: .white),
                ChannelDefinition(name: "Efecto", kind: .generic),
                ChannelDefinition(name: "Shutter", kind: .shutter),
            ]),
        ])

    static let movingSpot = FixtureProfile(
        manufacturer: "Genérico", name: "Cabeza móvil Spot", panRange: 540, tiltRange: 270,
        beamAngleMin: 12, beamAngleMax: 35,
        modes: [
            FixtureMode(name: "16 ch", channels: [
                ChannelDefinition(name: "Pan", kind: .pan),
                ChannelDefinition(name: "Pan fine", kind: .pan, fineLevel: 1),
                ChannelDefinition(name: "Tilt", kind: .tilt),
                ChannelDefinition(name: "Tilt fine", kind: .tilt, fineLevel: 1),
                ChannelDefinition(name: "Velocidad P/T", kind: .speed),
                ChannelDefinition(name: "Dimmer", kind: .intensity),
                ChannelDefinition(name: "Shutter", kind: .shutter, defaultValue: 255, ranges: [
                    ChannelRange(start: 0, end: 7, label: "Cerrado"),
                    ChannelRange(start: 8, end: 247, label: "Strobe"),
                    ChannelRange(start: 248, end: 255, label: "Abierto"),
                ]),
                ChannelDefinition(name: "Rueda de color", kind: .colorWheel, ranges: [
                    ChannelRange(start: 0, end: 15, label: "Blanco"),
                    ChannelRange(start: 16, end: 31, label: "Rojo"),
                    ChannelRange(start: 32, end: 47, label: "Naranja"),
                    ChannelRange(start: 48, end: 63, label: "Verde"),
                    ChannelRange(start: 64, end: 79, label: "Azul"),
                    ChannelRange(start: 80, end: 95, label: "Magenta"),
                ]),
                ChannelDefinition(name: "Gobo", kind: .gobo, ranges: (0..<8).map {
                    ChannelRange(start: $0 * 16, end: $0 * 16 + 15, label: $0 == 0 ? "Abierto" : "Gobo \($0)")
                }),
                ChannelDefinition(name: "Rotación gobo", kind: .generic),
                ChannelDefinition(name: "Prisma", kind: .prism),
                ChannelDefinition(name: "Foco", kind: .focus),
                ChannelDefinition(name: "Zoom", kind: .zoom),
                ChannelDefinition(name: "Iris", kind: .iris),
                ChannelDefinition(name: "Frost", kind: .generic),
                ChannelDefinition(name: "Control", kind: .control),
            ]),
        ])

    static let movingWash = FixtureProfile(
        manufacturer: "Genérico", name: "Cabeza móvil Wash RGBW", panRange: 540, tiltRange: 270,
        beamAngleMin: 8, beamAngleMax: 50,
        modes: [
            FixtureMode(name: "14 ch", channels: [
                ChannelDefinition(name: "Pan", kind: .pan),
                ChannelDefinition(name: "Pan fine", kind: .pan, fineLevel: 1),
                ChannelDefinition(name: "Tilt", kind: .tilt),
                ChannelDefinition(name: "Tilt fine", kind: .tilt, fineLevel: 1),
                ChannelDefinition(name: "Velocidad P/T", kind: .speed),
                ChannelDefinition(name: "Dimmer", kind: .intensity),
                ChannelDefinition(name: "Dimmer fine", kind: .intensity, fineLevel: 1),
                ChannelDefinition(name: "Shutter", kind: .shutter, defaultValue: 255),
                ChannelDefinition(name: "Rojo", kind: .red),
                ChannelDefinition(name: "Verde", kind: .green),
                ChannelDefinition(name: "Azul", kind: .blue),
                ChannelDefinition(name: "Blanco", kind: .white),
                ChannelDefinition(name: "Zoom", kind: .zoom),
                ChannelDefinition(name: "Control", kind: .control),
            ]),
        ])
}
