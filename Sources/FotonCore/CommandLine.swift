import Foundation

/// A parsed console command. Numbers are 1-based as shown in the UI (fixture number = patch position).
public enum Command: Equatable, Sendable {
    /// Select fixtures in this order; `add` keeps the current selection.
    case select([Int], add: Bool)
    case selectGroup(Int)
    /// Dimmer of the selection: absolute 0…1 or relative change.
    case at(Double, relative: Bool)
    case applyPreset(feature: Int, number: Int)
    case storeCue(Double?, list: Int?)
    case storePreset(feature: Int, number: Int?)
    case storeGroup(Int?)
    case go(list: Int?)
    case back(list: Int?)
    case goto(cue: Double, list: Int?)
    case off(list: Int?)
    case clear
    /// Selection follows marker n (0 stops following).
    case follow(marker: Int)
    case deleteCue(Double, list: Int?)
    case deletePreset(feature: Int, number: Int)
    case deleteGroup(Int)
}

public struct CommandError: Error, Equatable, LocalizedError {
    public let message: String
    public init(message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// Parses lines like `1 thru 4 at 50`, `group 2 preset 4.1`, `store cue 5 seq 2`, `goto cue 3`.
/// Spanish aliases work too: `luminaria 1 hasta 4 en lleno`, `grabar cue 2`, `seguir marcador 2`.
public enum CommandParser {
    enum Word: Equatable {
        case fixture, thru, at, full, zero, group, preset, store, cue, list, go, back, goto, off, clear, marker, follow, delete
    }

    static let words: [String: Word] = [
        "fixture": .fixture, "fix": .fixture, "f": .fixture, "luminaria": .fixture, "lum": .fixture,
        "thru": .thru, "through": .thru, "t": .thru, "hasta": .thru,
        "at": .at, "@": .at, "en": .at,
        "full": .full, "lleno": .full, "ff": .full,
        "zero": .zero, "cero": .zero, "out": .zero,
        "group": .group, "grupo": .group, "g": .group,
        "preset": .preset, "p": .preset,
        "store": .store, "grabar": .store, "guardar": .store, "s": .store,
        "cue": .cue, "q": .cue,
        "sequence": .list, "seq": .list, "secuencia": .list, "lista": .list, "exec": .list, "executor": .list,
        "go": .go, "back": .back, "atras": .back, "atrás": .back,
        "goto": .goto, "ir": .goto,
        "off": .off, "release": .off, "soltar": .off,
        "clear": .clear, "clr": .clear, "limpiar": .clear,
        "marker": .marker, "marcador": .marker, "m": .marker,
        "follow": .follow, "seguir": .follow,
        "delete": .delete, "borrar": .delete, "del": .delete,
    ]

    enum Token: Equatable {
        case word(Word)
        case number(String)
        case plus, minus
    }

    static func tokenize(_ line: String) throws -> [Token] {
        var spaced = line.lowercased()
        for symbol in ["+", "@"] { spaced = spaced.replacingOccurrences(of: symbol, with: " \(symbol) ") }
        // A minus is an operator unless it starts a relative value right after "at" (handled in parse).
        spaced = spaced.replacingOccurrences(of: "-", with: " - ")
        return try spaced.split(whereSeparator: \.isWhitespace).map { piece in
            let s = String(piece)
            if s == "+" { return .plus }
            if s == "-" { return .minus }
            if let w = words[s] { return .word(w) }
            if Double(s) != nil { return .number(s) }
            throw CommandError(message: "No entiendo «\(s)»")
        }
    }

    public static func parse(_ line: String) throws -> [Command] {
        var p = Parser(tokens: try tokenize(line))
        var commands: [Command] = []
        while !p.atEnd { commands.append(contentsOf: try p.clause()) }
        if commands.isEmpty { throw CommandError(message: "Escribe un comando") }
        return commands
    }

    struct Parser {
        var tokens: [Token]
        var i = 0

        var atEnd: Bool { i >= tokens.count }
        var peek: Token? { atEnd ? nil : tokens[i] }

        mutating func next() -> Token? {
            defer { i += 1 }
            return peek
        }

        mutating func accept(_ w: Word) -> Bool {
            if peek == .word(w) { i += 1; return true }
            return false
        }

        mutating func integer(_ what: String) throws -> Int {
            guard case .number(let s)? = next(), let n = Int(s) else {
                throw CommandError(message: "Falta el número de \(what)")
            }
            return n
        }

        /// Cue numbers may have decimals (1.5).
        mutating func decimal(_ what: String) throws -> Double {
            guard case .number(let s)? = next(), let n = Double(s) else {
                throw CommandError(message: "Falta el número de \(what)")
            }
            return n
        }

        mutating func optionalDecimal() -> Double? {
            if case .number(let s)? = peek, let n = Double(s) { i += 1; return n }
            return nil
        }

        mutating func optionalInteger() -> Int? {
            if case .number(let s)? = peek, let n = Int(s) { i += 1; return n }
            return nil
        }

        /// `feature.number` (e.g. 4.2) or just `feature`.
        mutating func presetAddress() throws -> (Int, Int?) {
            guard case .number(let s)? = next() else { throw CommandError(message: "Falta el preset, p. ej. 4.2") }
            let parts = s.split(separator: ".").compactMap { Int($0) }
            guard let feature = parts.first, (1...FeatureGroup.allCases.count).contains(feature) else {
                throw CommandError(message: "Tipo de preset inválido: 1 Dimmer, 2 Posición, 3 Gobo, 4 Color, 5 Haz, 6 Control")
            }
            return (feature, parts.count > 1 ? parts[1] : nil)
        }

        mutating func listSuffix() throws -> Int? {
            accept(.list) ? try integer("lista") : nil
        }

        /// `1 thru 4 + 6 - 2`: keeps the typed order (`4 thru 1` is reversed).
        mutating func selection() throws -> [Int] {
            var ids: [Int] = []
            func range(from a: Int) throws -> [Int] {
                guard accept(.thru) else { return [a] }
                let b = try integer("luminaria")
                return a <= b ? Array(a...b) : Array((b...a).reversed())
            }
            ids = try range(from: try integer("luminaria"))
            while let t = peek, t == .plus || t == .minus {
                i += 1
                let more = try range(from: try integer("luminaria"))
                if t == .plus {
                    ids += more.filter { !ids.contains($0) }
                } else {
                    ids.removeAll { more.contains($0) }
                }
            }
            return ids
        }

        mutating func atValue() throws -> Command {
            if accept(.full) { return .at(1, relative: false) }
            if accept(.zero) { return .at(0, relative: false) }
            var sign = 0.0
            if peek == .plus { sign = 1; i += 1 } else if peek == .minus { sign = -1; i += 1 }
            guard case .number(let s)? = next(), let v = Double(s) else {
                throw CommandError(message: "Falta el nivel después de At (0–100, Full, +10…)")
            }
            return sign == 0 ? .at(min(max(v, 0), 100) / 100, relative: false) : .at(sign * v / 100, relative: true)
        }

        /// Things that can follow a selection: At, Preset, Follow.
        mutating func selectionActions() throws -> [Command] {
            var out: [Command] = []
            while true {
                if accept(.at) {
                    out.append(try atValue())
                } else if accept(.full) {
                    out.append(.at(1, relative: false))
                } else if accept(.preset) {
                    let (f, n) = try presetAddress()
                    guard let n else { throw CommandError(message: "Indica el preset completo, p. ej. \(f).1") }
                    out.append(.applyPreset(feature: f, number: n))
                } else if accept(.follow) || peek == .word(.marker) {
                    _ = accept(.marker)
                    out.append(.follow(marker: accept(.off) ? 0 : try integer("marcador")))
                } else {
                    return out
                }
            }
        }

        mutating func clause() throws -> [Command] {
            guard let token = peek else { return [] }
            switch token {
            case .number:
                return [.select(try selection(), add: false)] + (try selectionActions())
            case .plus:
                i += 1
                _ = accept(.fixture)
                return [.select(try selection(), add: true)] + (try selectionActions())
            case .minus:
                throw CommandError(message: "«-» va después de una selección")
            case .word(let w):
                i += 1
                switch w {
                case .fixture:
                    return [.select(try selection(), add: false)] + (try selectionActions())
                case .group:
                    return [.selectGroup(try integer("grupo"))] + (try selectionActions())
                case .at:
                    return [try atValue()]
                case .full:
                    return [.at(1, relative: false)]
                case .preset:
                    let (f, n) = try presetAddress()
                    guard let n else { throw CommandError(message: "Indica el preset completo, p. ej. \(f).1") }
                    return [.applyPreset(feature: f, number: n)]
                case .follow, .marker:
                    _ = accept(.marker)
                    return [.follow(marker: accept(.off) ? 0 : try integer("marcador"))]
                case .store:
                    if accept(.preset) {
                        let (f, n) = try presetAddress()
                        return [.storePreset(feature: f, number: n)]
                    }
                    if accept(.group) { return [.storeGroup(optionalInteger())] }
                    _ = accept(.cue)
                    let number = optionalDecimal()
                    return [.storeCue(number, list: try listSuffix())]
                case .go:
                    return [.go(list: try listSuffix())]
                case .back:
                    return [.back(list: try listSuffix())]
                case .goto:
                    _ = accept(.cue)
                    let cue = try decimal("cue")
                    return [.goto(cue: cue, list: try listSuffix())]
                case .off:
                    return [.off(list: try listSuffix())]
                case .clear:
                    return [.clear]
                case .delete:
                    if accept(.preset) {
                        let (f, n) = try presetAddress()
                        guard let n else { throw CommandError(message: "Indica el preset completo, p. ej. \(f).1") }
                        return [.deletePreset(feature: f, number: n)]
                    }
                    if accept(.group) { return [.deleteGroup(try integer("grupo"))] }
                    _ = accept(.cue)
                    let cue = try decimal("cue")
                    return [.deleteCue(cue, list: try listSuffix())]
                case .list:
                    // "seq 2 go" style.
                    let list = try integer("lista")
                    if accept(.go) { return [.go(list: list)] }
                    if accept(.back) { return [.back(list: list)] }
                    if accept(.off) { return [.off(list: list)] }
                    throw CommandError(message: "Después de la lista va Go, Back u Off")
                case .thru, .cue, .zero:
                    throw CommandError(message: "Comando incompleto")
                }
            }
        }
    }
}
