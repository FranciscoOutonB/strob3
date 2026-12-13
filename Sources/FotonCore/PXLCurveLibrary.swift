import Foundation

/// Chauvet Professional COLORado PXL Curve 5 (DMX chart Rev. 3): a 1 m batten with five moving heads.
/// Each head: 60° pan, 200° tilt, an RGBW center lens with 3.2–39.8° zoom, and two linear strobes of four
/// cool-white and four warm-white sections, controlled as 8 cells. Every mode repeats one block per head
/// (channel 6 is "Control" on head 1 and "Reserved" on heads 2–5).
///
/// Two profiles:
/// - "(barra)": the whole batten as one fixture, each head a subfixture (own pan, tilt, dimmer, color,
///   zoom). A head's 8 cool / 8 warm strobe sections move together as its cool / warm white.
/// - "(cabeza)": one fixture per head, patched five times in a row; its 8 strobe sections are cells.
extension BuiltInLibrary {
    static let pxlCurveProfiles: [FixtureProfile] = [pxlCurve5Bar, pxlCurve5Head]

    static let pxlCurve5Bar = PXL.profile(name: "COLORado PXL Curve 5 (barra)", heads: [1, 2, 3, 4, 5])
    static let pxlCurve5Head = PXL.profile(name: "COLORado PXL Curve 5 (cabeza)", heads: [nil])
}

private enum PXL {
    static func profile(name: String, heads: [Int?]) -> FixtureProfile {
        let suffix = heads.count > 1 ? "" : " por cabeza"
        func mode(_ title: String, _ block: (Int?) -> [ChannelDefinition]) -> FixtureMode {
            let channels = heads.flatMap(block)
            return FixtureMode(name: "\(title) (\(channels.count) ch\(suffix))", channels: channels)
        }
        return FixtureProfile(
            manufacturer: "Chauvet Professional", name: name,
            panRange: 60, tiltRange: 200, beamAngleMin: 3.2, beamAngleMax: 39.8,
            modes: [mode("Standard", standard), mode("Basic", basic), mode("Basic High Resolution", basicHighRes),
                    mode("Basic Raw", basicRaw), mode("Advanced", advanced)])
    }

    static func r(_ start: Int, _ end: Int, _ label: String) -> ChannelRange {
        ChannelRange(start: start, end: end, label: label)
    }

    static let control: [ChannelRange] = [
        r(0, 9, "Sin función"), r(10, 14, "Blackout al mover P/T"), r(15, 19, "Reservado"),
        r(20, 24, "Mezcla RGBW (aditiva)"), r(25, 29, "Mezcla CMY (sustractiva)"), r(30, 39, "Sin función"),
        r(40, 44, "Color preset HTP on"), r(45, 49, "Color preset HTP off"), r(50, 54, "Reset pan"),
        r(55, 59, "Reset tilt"), r(60, 64, "Reset zoom"), r(65, 66, "Reset zoom modo teatro on"),
        r(67, 69, "Reset zoom modo teatro off"), r(70, 74, "Reset total"), r(75, 84, "Sin función"),
        r(85, 89, "Pan invertido"), r(90, 94, "Tilt invertido"), r(95, 99, "Pan normal"), r(100, 104, "Tilt normal"),
        r(105, 109, "Reservado"), r(110, 119, "Sin función"), r(120, 134, "Reservado"), r(135, 139, "Dimmer rápido"),
        r(140, 144, "Dimmer suave"), r(145, 149, "Curva lineal"), r(150, 154, "Curva cuadrada"),
        r(155, 159, "Curva cuadrada inversa"), r(160, 164, "Curva S"), r(165, 169, "Modo blanco"),
        r(170, 174, "Modo full"), r(175, 179, "PWM 600 Hz"), r(180, 184, "PWM 1200 Hz"), r(185, 189, "PWM 2000 Hz"),
        r(190, 194, "PWM 4000 Hz"), r(195, 199, "PWM 6000 Hz"), r(200, 204, "PWM 15 kHz"), r(205, 239, "Reservado"),
        r(240, 244, "P/T rápido"), r(245, 249, "P/T suave"), r(250, 255, "Reservado"),
    ]

    /// Strobe chart. "Off" closes the output, so the default is "On" (open). Every strobe goes fast → slow.
    static let strobe: [ChannelRange] = [
        r(0, 19, "Apagado"), r(20, 24, "Abierto"), r(25, 64, "Strobe"), r(65, 69, "Abierto"),
        r(70, 84, "Strobe 100→0 %"), r(85, 89, "Abierto"), r(90, 104, "Strobe 0→100 %"), r(105, 109, "Abierto"),
        r(110, 124, "Strobe aleatorio"), r(125, 129, "Abierto"), r(130, 144, "Aleatorio 100→0 %"),
        r(145, 149, "Abierto"), r(150, 164, "Aleatorio 0→100 %"), r(165, 169, "Abierto"), r(170, 184, "Pulso"),
        r(185, 189, "Abierto"), r(190, 204, "Pulso aleatorio"), r(205, 209, "Abierto"), r(210, 224, "Strobe 0→100→0 %"),
        r(225, 229, "Abierto"), r(230, 244, "Pulso"), r(245, 255, "Abierto"),
    ]

    static let colorMacro: [ChannelRange] = [
        r(0, 0, "Sin función"), r(1, 2, "3200K"), r(3, 4, "4000K"), r(5, 6, "2700K"), r(7, 8, "4200K"),
        r(9, 10, "5600K"), r(11, 12, "6500K"), r(13, 14, "7500K"), r(15, 48, "Azul → cian"), r(49, 49, "Cian"),
        r(50, 86, "Cian → verde"), r(87, 87, "Verde"), r(88, 124, "Verde → amarillo"), r(125, 125, "Amarillo"),
        r(126, 162, "Amarillo → rojo"), r(163, 163, "Rojo"), r(164, 201, "Rojo → magenta"), r(202, 202, "Magenta"),
        r(203, 238, "Magenta → azul"), r(239, 239, "Azul"), r(240, 247, "Fade de color rápido→lento"),
        r(248, 255, "Snap de color rápido→lento"),
    ]

    static let ctc: [ChannelRange] = [r(0, 9, "Sin función"), r(10, 255, "2700 → 10000K")]
    static let cellCTC: [ChannelRange] = [r(0, 9, "Sin función"), r(10, 255, "Presets de temperatura")]
    static let pattern: [ChannelRange] = [r(0, 0, "Sin función"), r(1, 215, "Patrón 1–215"), r(216, 255, "Patrón 216")]
    static let macroSpeed: [ChannelRange] = [r(0, 127, "Rápido → lento"), r(128, 128, "Detenido"), r(129, 255, "Lento → rápido")]
    static let cellsMacro: [ChannelRange] = {
        var list = [r(0, 15, "Sin función")]
        for k in 1...34 { list.append(r(16 + (k - 1) * 2, 17 + (k - 1) * 2, "Macro \(k)")) }
        list.append(r(84, 135, "Macro 35 (principal)"))
        for k in 36...69 { list.append(r(136 + (k - 36) * 2, 137 + (k - 36) * 2, "Macro \(k)")) }
        list.append(r(204, 255, "Macro 70 (principal)"))
        return list
    }()

    /// Channel builder for one head. `head` nil: the single-head profile (center = whole fixture,
    /// strobe sections = cells 1–8). `head` n: the batten profile (everything on cell n, names prefixed).
    struct Head {
        let head: Int?

        var prefix: String { head.map { "C\($0) " } ?? "" }

        func ch(_ name: String, _ kind: ChannelKind, fine: Int = 0, section: Int? = nil, defaultValue: Int = 0,
                _ ranges: [ChannelRange] = []) -> ChannelDefinition {
            var c = ChannelDefinition(name: prefix + name, kind: kind, fineLevel: fine, defaultValue: defaultValue,
                                      ranges: ranges)
            c.cell = head ?? section ?? 0
            return c
        }

        /// Pan, tilt, speed and control (channels 1–6 of every head).
        var motion: [ChannelDefinition] {
            [ch("Pan", .pan, defaultValue: 128), ch("Pan fine", .pan, fine: 1),
             ch("Tilt", .tilt, defaultValue: 128), ch("Tilt fine", .tilt, fine: 1),
             ch("Velocidad P/T", .speed),
             head.map { $0 == 1 ? ch("Control", .control, control) : ch("Reservado", .generic) }
                ?? ch("Control (cabeza 1; reservado en 2–5)", .control, control)]
        }

        func center(fineColor: Bool, fineCTC: Bool = false) -> [ChannelDefinition] {
            var list = [ch("Dimmer", .intensity), ch("Dimmer fine", .intensity, fine: 1)]
            for (name, kind) in [("Rojo", ChannelKind.red), ("Verde", .green), ("Azul", .blue), ("Blanco", .white)] {
                list.append(ch(name, kind))
                if fineColor { list.append(ch("\(name) fine", kind, fine: 1)) }
            }
            list.append(ch("CTC", .generic, ctc))
            if fineCTC { list.append(ch("CTC fine", .generic)) }
            list += [ch("Zoom", .zoom), ch("Zoom fine", .zoom, fine: 1),
                     ch("Strobe", .shutter, defaultValue: 22, strobe), ch("Macro de color", .generic, colorMacro)]
            return list
        }

        func sections(fine: Bool, ctc: Bool) -> [ChannelDefinition] {
            var list: [ChannelDefinition] = []
            for n in 1...8 {
                list.append(ch("Blanco frío \(n)", .coolWhite, section: n))
                if fine { list.append(ch("Blanco frío \(n) fine", .coolWhite, fine: 1, section: n)) }
                list.append(ch("Blanco cálido \(n)", .warmWhite, section: n))
                if fine { list.append(ch("Blanco cálido \(n) fine", .warmWhite, fine: 1, section: n)) }
                if ctc { list.append(ch("CTC celda \(n)", .generic, section: n, cellCTC)) }
            }
            return list
        }

        func effects(_ what: String) -> [ChannelDefinition] {
            [ch("Strobe \(what)", .generic, defaultValue: 22, strobe), ch("Patrón \(what)", .generic, pattern),
             ch("Macro \(what)", .generic, cellsMacro), ch("Velocidad macro \(what)", .generic, macroSpeed),
             ch("Retardo macro \(what)", .generic)]
        }
    }

    static func standard(_ h: Int?) -> [ChannelDefinition] {
        let x = Head(head: h)
        return x.motion + x.center(fineColor: false) + x.sections(fine: false, ctc: false)
            + [x.ch("CTC celdas", .generic, cellCTC)] + x.effects("celdas")
    }

    static func basic(_ h: Int?) -> [ChannelDefinition] {
        let x = Head(head: h)
        return x.motion + x.center(fineColor: false)
            + [x.ch("Dimmer celdas", .generic), x.ch("CTC celdas", .generic, cellCTC)] + x.effects("celdas")
    }

    static func basicHighRes(_ h: Int?) -> [ChannelDefinition] {
        let x = Head(head: h)
        return x.motion + x.center(fineColor: true, fineCTC: true)
            + [x.ch("Dimmer celdas", .generic), x.ch("Dimmer celdas fine", .generic),
               x.ch("CTC celdas", .generic, cellCTC), x.ch("CTC celdas fine", .generic)] + x.effects("celdas")
    }

    static func basicRaw(_ h: Int?) -> [ChannelDefinition] {
        let x = Head(head: h)
        return x.motion + x.center(fineColor: true) + x.sections(fine: false, ctc: false)
            + [x.ch("Strobe blanco frío", .generic, defaultValue: 22, strobe),
               x.ch("Strobe blanco cálido", .generic, defaultValue: 22, strobe)]
    }

    static func advanced(_ h: Int?) -> [ChannelDefinition] {
        let x = Head(head: h)
        return x.motion + x.center(fineColor: true) + x.sections(fine: true, ctc: true)
            + x.effects("blanco frío") + x.effects("blanco cálido")
    }
}
