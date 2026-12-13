import Foundation

/// Generic fixtures as patched in grandMA (channel order taken from the MA fixture types). DMX ranges
/// that weren't in the MA sheet (wheels, lamp, macros) are left as raw channels to set by hand.
extension BuiltInLibrary {
    static let rigProfiles: [FixtureProfile] = [parRGBWAUV, spotR10, colorStrikeMovil, strobeXtended] + pxlCurveProfiles

    private static func cellChannel(_ name: String, _ kind: ChannelKind, cell: Int, defaultValue: Int = 0) -> ChannelDefinition {
        var c = ChannelDefinition(name: name, kind: kind, defaultValue: defaultValue)
        c.cell = cell
        return c
    }

    /// PAR RGBWA+UV, 10 ch.
    static let parRGBWAUV = FixtureProfile(
        manufacturer: "Genérico", name: "Par RGBWAUV", beamAngleMin: 25, beamAngleMax: 25,
        modes: [FixtureMode(name: "10 ch", channels: [
            ChannelDefinition(name: "Dimmer", kind: .intensity),
            ChannelDefinition(name: "Rojo", kind: .red),
            ChannelDefinition(name: "Verde", kind: .green),
            ChannelDefinition(name: "Azul", kind: .blue),
            ChannelDefinition(name: "Blanco", kind: .white),
            ChannelDefinition(name: "Ámbar", kind: .amber),
            ChannelDefinition(name: "UV", kind: .uv),
            ChannelDefinition(name: "Strobe", kind: .shutter, ranges: [
                ChannelRange(start: 0, end: 9, label: "Abierto"),
                ChannelRange(start: 10, end: 255, label: "Strobe lento→rápido"),
            ]),
            ChannelDefinition(name: "Macros de color", kind: .generic),
            ChannelDefinition(name: "Modo", kind: .control),
        ])])

    /// 10R beam/spot moving head, 24 ch (MA "Spot R10 Enhanced"). Channels 8, 9, 13 and 21 aren't
    /// used by the MA fixture type.
    static let spotR10 = FixtureProfile(
        manufacturer: "Genérico", name: "Spot R10 Enhanced", panRange: 540, tiltRange: 270,
        beamAngleMin: 2, beamAngleMax: 20,
        modes: [FixtureMode(name: "24 ch", channels: [
            ChannelDefinition(name: "Pan", kind: .pan),
            ChannelDefinition(name: "Pan fine", kind: .pan, fineLevel: 1),
            ChannelDefinition(name: "Tilt", kind: .tilt),
            ChannelDefinition(name: "Tilt fine", kind: .tilt, fineLevel: 1),
            ChannelDefinition(name: "Velocidad P/T", kind: .speed),
            ChannelDefinition(name: "Lámpara", kind: .control),
            ChannelDefinition(name: "Rueda de color", kind: .colorWheel),
            ChannelDefinition(name: "Canal 8", kind: .generic),
            ChannelDefinition(name: "Canal 9", kind: .generic),
            ChannelDefinition(name: "Gobo 1", kind: .gobo),
            ChannelDefinition(name: "Gobo 2", kind: .generic),
            ChannelDefinition(name: "Rotación gobo 1", kind: .generic),
            ChannelDefinition(name: "Canal 13", kind: .generic),
            ChannelDefinition(name: "Prisma", kind: .prism),
            ChannelDefinition(name: "Rotación prisma", kind: .generic),
            ChannelDefinition(name: "Frost", kind: .generic),
            ChannelDefinition(name: "Zoom", kind: .zoom),
            ChannelDefinition(name: "Zoom fine", kind: .zoom, fineLevel: 1),
            ChannelDefinition(name: "Foco", kind: .focus),
            ChannelDefinition(name: "Foco fine", kind: .focus, fineLevel: 1),
            ChannelDefinition(name: "Canal 21", kind: .generic),
            ChannelDefinition(name: "Shutter", kind: .shutter, defaultValue: 255),
            ChannelDefinition(name: "Dimmer", kind: .intensity),
            ChannelDefinition(name: "CTO", kind: .generic),
        ])])

    /// Motorized strobe bar, 52 ch: tilt, then 12 RGB cells, then 12 white cells (one per RGB cell).
    static let colorStrikeMovil: FixtureProfile = {
        var channels = [ChannelDefinition(name: "Tilt", kind: .tilt, defaultValue: 128),
                        ChannelDefinition(name: "Tilt fine", kind: .tilt, fineLevel: 1),
                        ChannelDefinition(name: "Velocidad tilt", kind: .speed)]
        for n in 1...12 {
            channels += [cellChannel("Rojo \(n)", .red, cell: n), cellChannel("Verde \(n)", .green, cell: n),
                         cellChannel("Azul \(n)", .blue, cell: n)]
        }
        for n in 1...12 { channels.append(cellChannel("Blanco \(n)", .white, cell: n)) }
        channels.append(ChannelDefinition(name: "Reset", kind: .control))
        return FixtureProfile(manufacturer: "Genérico", name: "Color Strike Movil", panRange: 0, tiltRange: 180,
                              beamAngleMin: 30, beamAngleMax: 30, modes: [FixtureMode(name: "52 ch", channels: channels)])
    }()

    /// Pixel strobe, 154 ch: master dimmer and strobe, 48 RGB pixels, then 8 white zones (each over six pixels).
    static let strobeXtended: FixtureProfile = {
        var channels = [ChannelDefinition(name: "Dimmer", kind: .intensity),
                        ChannelDefinition(name: "Strobe", kind: .shutter)]
        for n in 1...48 {
            channels += [cellChannel("Rojo \(n)", .red, cell: n), cellChannel("Verde \(n)", .green, cell: n),
                         cellChannel("Azul \(n)", .blue, cell: n)]
        }
        // White zone k sits over pixels 6k-5…6k; it goes with the first pixel of its zone.
        for k in 1...8 { channels.append(cellChannel("Blanco \(k)", .white, cell: (k - 1) * 6 + 1)) }
        return FixtureProfile(manufacturer: "Genérico", name: "Strobe Xtended", beamAngleMin: 60, beamAngleMax: 60,
                              modes: [FixtureMode(name: "154 ch", channels: channels)])
    }()
}
