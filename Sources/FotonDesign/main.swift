import Foundation
import FotonCore

// foton-design: design Foton layouts from Claude Code (MCP over stdio) or the shell.
//   foton-design mcp                         MCP server (stdio)
//   foton-design <op> ['{json}'] [--file F]  one operation, on the open show or on file F

let port = ProcessInfo.processInfo.environment["FOTON_DESIGN_PORT"].flatMap(Int.init) ?? 47811

enum Run {
    /// Sends a request to the show open in Foton, or applies it to `file` when given.
    static func call(_ request: [String: Any], file: String?) throws -> [String: Any] {
        var request = request
        // Library files are read and converted here, so Foton gets ready profiles and its main thread
        // (which drives the output) never parses a GDTF.
        if request["op"] as? String == "import_library", request["profiles"] == nil {
            let list = DesignOps.paths(request)
            guard !list.isEmpty else { throw DesignOps.Failure("Falta \"path\" o \"paths\"") }
            let profiles = try DesignOps.loadProfiles(paths: list)
            request["profiles"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(profiles))
            request["path"] = nil
            request["paths"] = nil
        }
        if let file { return try applyToFile(request, path: file) }
        var http = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/design")!)
        http.httpMethod = "POST"
        http.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // STROB3 writes this file when it starts; only this user can read it.
        if let token = DesignToken.read() { http.setValue(token, forHTTPHeaderField: "X-Design-Token") }
        http.httpBody = try JSONSerialization.data(withJSONObject: request)
        http.timeoutInterval = 10
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var result: Result<[String: Any], Error> = .failure(DesignOps.Failure("Sin respuesta"))
        URLSession.shared.dataTask(with: http) { data, _, error in
            defer { done.signal() }
            if error != nil {
                result = .failure(DesignOps.Failure("Foton no está abierto (o no escucha en el puerto \(port)). Ábrelo, o pasa \"file\" para editar un show guardado."))
                return
            }
            let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            if let message = json["error"] as? String {
                result = .failure(DesignOps.Failure(message))
            } else {
                result = .success(json)
            }
        }.resume()
        done.wait()
        return try result.get()
    }

    static func applyToFile(_ request: [String: Any], path: String) throws -> [String: Any] {
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        var show = try JSONDecoder().decode(Show.self, from: Data(contentsOf: url))
        var seen = Set<String>()
        let library = (BuiltInLibrary.profiles + show.library).filter { seen.insert($0.id).inserted }
        var result = try DesignOps.apply(request, to: &show, library: library)
        if let op = request["op"] as? String, !DesignOps.readOnly.contains(op) {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(show).write(to: url, options: .atomic)
            result["file"] = url.path
        }
        return result
    }

    /// grandMA3 export of a saved show: the Lua (groups, presets, cue lists, phasers, pattern groups) and one
    /// video per pixel pattern, next to it, or in media/videos when the folder is gma3_library.
    static func exportMA3(show path: String, folder: String?) throws -> [String: Any] {
        let showURL = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        let show = try JSONDecoder().decode(Show.self, from: Data(contentsOf: showURL))
        let base = showURL.deletingPathExtension().deletingPathExtension().lastPathComponent
        let library = URL(fileURLWithPath: ((folder ?? "~/MALightingTechnology/gma3_library") as NSString).expandingTildeInPath)
        let videoFolder = library.lastPathComponent == "gma3_library" ? library.appendingPathComponent("media/videos") : library
        try FileManager.default.createDirectory(at: videoFolder, withIntermediateDirectories: true)
        var options = MA3Export.Options()
        var patterns: [[String: Any]] = []
        for p in show.patterns {
            let safe = p.name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: " ", with: "_")
            let url = videoFolder.appendingPathComponent("\(base)-\(safe).mp4")
            do {
                let info = try PatternExport.writeVideo(p, fixtures: show.fixtures, bpm: show.bpm, to: url)
                options.patternVideos[p.id] = url.lastPathComponent
                patterns.append(["name": p.name, "video": url.path, "cells": "\(info.columns)x\(info.rows)",
                                 "seconds": (info.seconds * 100).rounded() / 100, "loops_exactly": info.loopsExactly])
            } catch {
                patterns.append(["name": p.name, "error": error.localizedDescription])
            }
        }
        let lua = library.appendingPathComponent("\(base).lua")
        try MA3Export.lua(show, name: base, options: options).write(to: lua, atomically: true, encoding: .utf8)
        let mvrFolder = library.lastPathComponent == "gma3_library" ? library.appendingPathComponent("mvr") : library
        try FileManager.default.createDirectory(at: mvrFolder, withIntermediateDirectories: true)
        let mvr = mvrFolder.appendingPathComponent("\(base).mvr")
        try MVR.export(show.fixtures, layerName: base).write(to: mvr)
        return ["lua": lua.path, "mvr": mvr.path, "groups": show.groups.count, "presets": show.presets.count,
                "cue_lists": show.cueLists.count, "phasers": show.phasers.count, "patterns": patterns,
                "next": "En MA3: Partial Show Read del MVR, luego LuaFile \"\(lua.path)\". Para cada patrón: importa su video al pool de Videos, crea un Bitmap con él (Content Mode: Clip) y aplícalo al grupo «Patrón …» (At Bitmap)."]
    }

    static func text(_ json: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: - Tools

struct Tool {
    let name: String
    let description: String
    let properties: [String: Any]
    var required: [String] = []
}

let fixturesArg: [String: Any] = ["description": "Luminarias por número: \"1-6, 9\", [1,2,3], \"all\" o \"group:Nombre\"",
                                  "anyOf": [["type": "string"], ["type": "array", "items": ["type": "integer"]]]]
let vec3: [String: Any] = ["type": "array", "items": ["type": "number"], "minItems": 3, "maxItems": 3]
let layoutArg: [String: Any] = [
    "type": "object",
    "description": "Arreglo. circle/arc: center [x,y,z] (y = altura), radius, start_angle (0 = fondo, horario visto desde arriba), sweep (arc), clockwise, facing outward|inward|radial|fixed, yaw_offset. line: center, spacing, line_angle (0 = a lo largo de X), yaw. grid: center, spacing, columns, yaw.",
    "properties": [
        "shape": ["type": "string", "enum": ["circle", "arc", "line", "grid"]],
        "center": vec3, "radius": ["type": "number"], "start_angle": ["type": "number"], "sweep": ["type": "number"],
        "spacing": ["type": "number"], "columns": ["type": "integer"], "line_angle": ["type": "number"],
        "facing": ["type": "string", "enum": ["outward", "inward", "radial", "fixed"]],
        "yaw": ["type": "number"], "yaw_offset": ["type": "number"], "clockwise": ["type": "boolean"],
    ],
]
let fileArg: [String: Any] = ["type": "string", "description": "Opcional: ruta de un show .foton/.json para editarlo sin Foton abierto. Sin esto, edita el show abierto en Foton (con deshacer)."]

let tools: [Tool] = [
    Tool(name: "summary", description: "Estado del diseño: venue y áreas, luminarias (número, perfil, modo, patch, posición, rotación, celdas), grupos y marcadores. Úsalo primero.",
         properties: [:]),
    Tool(name: "profiles", description: "Perfiles disponibles (integrados y de la librería del show) con sus modos, canales y celdas.",
         properties: [:]),
    Tool(name: "add_fixtures", description: "Agrega luminarias de un perfil, las patchea (automático: solo hacia adelante, sin pisar) y opcionalmente las acomoda en un arreglo y las agrupa.",
         properties: ["profile": ["type": "string", "description": "id o parte del nombre del perfil"],
                      "mode": ["description": "índice o nombre del modo (default 0)", "anyOf": [["type": "integer"], ["type": "string"]]],
                      "count": ["type": "integer"], "name": ["type": "string", "description": "prefijo del nombre"],
                      "number": ["type": "integer", "description": "número de la primera (default: siguiente libre)"],
                      "universe": ["type": "integer"], "address": ["type": "integer", "description": "dirección inicial manual"],
                      "layout": layoutArg, "group": ["type": "string", "description": "crea/reemplaza este grupo con las nuevas"]],
         required: ["profile", "count"]),
    Tool(name: "arrange", description: "Acomoda luminarias existentes (en el orden dado) en círculo, arco, línea o rejilla.",
         properties: ["fixtures": fixturesArg, "layout": layoutArg], required: ["fixtures", "layout"]),
    Tool(name: "transform", description: "Mueve o rota luminarias: position absoluta, offset relativo, rotation [x,y,z] absoluta o yaw_delta en grados.",
         properties: ["fixtures": fixturesArg, "position": vec3, "offset": vec3, "rotation": vec3, "yaw_delta": ["type": "number"]],
         required: ["fixtures"]),
    Tool(name: "delete_fixtures", description: "Borra luminarias (y las quita de los grupos).",
         properties: ["fixtures": fixturesArg], required: ["fixtures"]),
    Tool(name: "patch", description: "Repatchea luminarias en orden: desde address manual en universe, o automático hacia adelante.",
         properties: ["fixtures": fixturesArg, "universe": ["type": "integer"], "address": ["type": "integer"]],
         required: ["fixtures"]),
    Tool(name: "group", description: "Crea o reemplaza un grupo con las luminarias en ese orden (el orden define el desfase de phasers). delete: true lo borra.",
         properties: ["name": ["type": "string"], "fixtures": fixturesArg, "delete": ["type": "boolean"]], required: ["name"]),
    Tool(name: "venue", description: "Tamaño del venue (width, depth, height en m) y áreas: area {name, kind stage|audience|booth|bar|structure|other, shape rectangle|ellipse, x, z, width, depth, elevation, rotation}; crea o actualiza por nombre. remove_area, clear_areas.",
         properties: ["name": ["type": "string"], "width": ["type": "number"], "depth": ["type": "number"], "height": ["type": "number"],
                      "area": ["type": "object"], "remove_area": ["type": "string"], "clear_areas": ["type": "boolean"]]),
    Tool(name: "import_library", description: "Importa perfiles (GDTF .gdtf, Open Fixture Library .json o perfiles exportados por Foton) a la librería del show y reemplaza la copia anterior del mismo aparato. Por defecto también actualiza las luminarias que usan ese perfil (mismo modo por nombre; se conservan posición, número, patch, cues, presets y grupos). Así se recuperan, por ejemplo, los colores de las ruedas de color de un GDTF.",
         properties: ["path": ["type": "string", "description": "ruta de un archivo en esta Mac"],
                      "paths": ["type": "array", "items": ["type": "string"], "description": "varias rutas"],
                      "update_fixtures": ["type": "boolean", "description": "actualizar las luminarias que usan el perfil (default true)"]]),
    Tool(name: "replace_type", description: "Cambia el tipo (perfil y modo) de luminarias existentes. Se conservan posición, rotación, número, patch, cues, presets y grupos; los valores pasan por función. Sin mode, cada una conserva su modo por nombre si el perfil nuevo lo tiene.",
         properties: ["fixtures": fixturesArg, "profile": ["type": "string", "description": "id o parte del nombre del perfil"],
                      "mode": ["description": "índice o nombre del modo", "anyOf": [["type": "integer"], ["type": "string"]]],
                      "repatch": ["type": "boolean", "description": "repatchear hacia adelante las que ya no caben (default false)"]],
         required: ["fixtures", "profile"]),
    Tool(name: "export_grandma3", description: "Exporta un show guardado de Foton para grandMA3: el rig como MVR, un Lua con grupos, presets, una secuencia por lista de cues y una por phaser, y por cada patrón de píxeles un video MP4 y un grupo con sus celdas en la Selection Grid. Necesita file (el .json del show); folder por defecto ~/MALightingTechnology/gma3_library.",
         properties: ["folder": ["type": "string", "description": "carpeta de salida (default: la librería de grandMA3)"]],
         required: ["file"]),
    Tool(name: "cue_list", description: "Crea una lista de cues (un executor) o reemplaza los cues de la que tenga ese nombre. cues: [{name, number, fade, looks: [{fixtures, dimmer 0-1, rgb [r,g,b] 0-255 o colors [[r,g,b],…] repartidos entre las luminarias, white 0-255}]}].",
         properties: ["name": ["type": "string"], "cues": ["type": "array", "items": ["type": "object"]]], required: ["name", "cues"]),
    Tool(name: "marker", description: "Crea o mueve un marcador (punto que las cabezas pueden seguir).",
         properties: ["name": ["type": "string"], "position": vec3], required: ["name"]),
]

// MARK: - MCP (JSON-RPC over stdio, one message per line)

func mcp() {
    func send(_ message: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: message) else { return }
        FileHandle.standardOutput.write(data + Data("\n".utf8))
    }
    while let line = readLine(strippingNewline: true) {
        guard let message = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              let method = message["method"] as? String else { continue }
        let id = message["id"]
        let params = message["params"] as? [String: Any] ?? [:]
        func reply(_ result: [String: Any]) { if let id { send(["jsonrpc": "2.0", "id": id, "result": result]) } }
        switch method {
        case "initialize":
            reply(["protocolVersion": params["protocolVersion"] as? String ?? "2025-06-18",
                   "capabilities": ["tools": [:]],
                   "serverInfo": ["name": "foton", "version": "1.0"],
                   "instructions": "Diseña el rig de Foton (consola DMX): luminarias, arreglos, patch, grupos, venue y marcadores. Empieza con summary y profiles. Metros; y es altura; +z hacia el público."])
        case "tools/list":
            reply(["tools": tools.map { t in
                var props = t.properties
                props["file"] = fileArg
                var schema: [String: Any] = ["type": "object", "properties": props]
                if !t.required.isEmpty { schema["required"] = t.required }
                return ["name": t.name, "description": t.description, "inputSchema": schema] as [String: Any]
            }])
        case "tools/call":
            let name = params["name"] as? String ?? ""
            var args = params["arguments"] as? [String: Any] ?? [:]
            let file = args.removeValue(forKey: "file") as? String
            args["op"] = name
            do {
                guard tools.contains(where: { $0.name == name }) else { throw DesignOps.Failure("Herramienta desconocida: \(name)") }
                if name == "export_grandma3" {
                    guard let file else { throw DesignOps.Failure("Falta \"file\": la ruta del show guardado (.json)") }
                    reply(["content": [["type": "text", "text": Run.text(try Run.exportMA3(show: file, folder: args["folder"] as? String))]]])
                    continue
                }
                reply(["content": [["type": "text", "text": Run.text(try Run.call(args, file: file))]]])
            } catch {
                reply(["content": [["type": "text", "text": error.localizedDescription]], "isError": true])
            }
        case "ping":
            reply([:])
        default:
            if let id { send(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Método no soportado: \(method)"]]) }
        }
    }
}

// MARK: - CLI

var args = Array(CommandLine.arguments.dropFirst())
var file: String?
if let i = args.firstIndex(of: "--file"), i + 1 < args.count {
    file = args[i + 1]
    args.removeSubrange(i...(i + 1))
}
guard let command = args.first else {
    print("""
    foton-design — diseña layouts de Foton
      foton-design mcp                              servidor MCP (stdio) para Claude Code
      foton-design summary [--file show.foton]
      foton-design <op> '{"arg": ...}' [--file show.foton]
      foton-design export-mvr <show.json> <salida.mvr>   rig + GDTF para grandMA3, Depence…
      foton-design export-ma3 <show.json> <salida.lua>   grupos, presets, cues y phasers para grandMA3
      foton-design export-patch <show.json> [carpeta] [--nodes 1,2] [--note "…"]   patch list CSV + HTML imprimible
    Operaciones: \(tools.map(\.name).joined(separator: ", "))
    Ejemplo: foton-design add_fixtures '{"profile":"Spot R10","count":8,"layout":{"shape":"line","center":[0,6,-2],"spacing":1.5},"group":"Spots"}'
    """)
    exit(0)
}
if command == "djtest" {
    // foton-design djtest <ip> <player> [slot] [rekordboxID]: tries a dbserver fetch posing as players 1–6.
    let ip = args.count > 1 ? args[1] : ""
    let player = args.count > 2 ? Int(args[2]) ?? 1 : 1
    let slot = args.count > 3 ? Int(args[3]) ?? 3 : 3
    let id = args.count > 4 ? Int(args[4]) ?? 1 : 1
    for device in 1...6 {
        do {
            let t = try DBServerClient.fetch(ip: ip, key: TrackKey(player: player, slot: slot, trackType: 1, rekordboxID: id), device: UInt8(device))
            print("pidiendo como \(device): OK «\(t.title)» · \(t.artist) · \(t.bpm ?? 0) BPM · grid \(t.beatGrid.count) · color \(t.colorWaveform.count)")
        } catch {
            print("pidiendo como \(device): \(error)")
        }
    }
    exit(0)
}
if command == "djnfs" {
    // foton-design djnfs <ip> [slot] [rekordboxID]: reads a track's metadata from the player's media over NFS.
    let ip = args.count > 1 ? args[1] : ""
    let slot = args.count > 2 ? Int(args[2]) ?? 3 : 3
    do {
        let start = Date()
        let library = PlayerMediaLibrary()
        let pdb = try library.database(ip: ip, slot: slot)
        print("export.pdb: \(pdb.tracks.count) canciones en \(String(format: "%.1f", Date().timeIntervalSince(start))) s")
        let id = args.count > 3 ? Int(args[3]) ?? 0 : pdb.tracks.keys.sorted().first ?? 0
        let t0 = Date()
        let t = try library.metadata(ip: ip, slot: slot, rekordboxID: id)
        print("id \(id): «\(t.title)» · \(t.artist) · \(t.bpm ?? 0) BPM · \(t.key) · grid \(t.beatGrid.count) · cues \(t.cues.count) · color \(t.colorWaveform.count) · estructura \(t.structure != nil) · arte \(t.artwork?.count ?? 0) B · \(String(format: "%.1f", Date().timeIntervalSince(t0))) s")
    } catch {
        print("Error: \(error.localizedDescription)")
    }
    exit(0)
}
if command == "export-mvr" {
    // foton-design export-mvr <show.json> <out.mvr>: the rig as MVR, with a GDTF per fixture type.
    guard args.count > 2 else { print("Uso: foton-design export-mvr <show.json> <salida.mvr>"); exit(1) }
    do {
        let show = try JSONDecoder().decode(Show.self, from: Data(contentsOf: URL(fileURLWithPath: args[1])))
        let name = URL(fileURLWithPath: args[1]).deletingPathExtension().lastPathComponent
        try MVR.export(show.fixtures, layerName: name).write(to: URL(fileURLWithPath: args[2]))
        print("MVR: \(show.fixtures.count) luminarias, \(Set(show.fixtures.map(\.profile.id)).count) tipos → \(args[2])")
    } catch {
        print("Error: \(error.localizedDescription)"); exit(1)
    }
    exit(0)
}
if command == "export-ma3" {
    // foton-design export-ma3 <show.json> [carpeta]: MVR, Lua and pattern videos for grandMA3
    // (default folder ~/MALightingTechnology/gma3_library).
    guard args.count > 1 else { print("Uso: foton-design export-ma3 <show.json> [carpeta]"); exit(1) }
    do {
        print(Run.text(try Run.exportMA3(show: args[1], folder: args.count > 2 ? args[2] : nil)))
    } catch {
        print("Error: \(error.localizedDescription)"); exit(1)
    }
    exit(0)
}
if command == "export-patch" {
    // foton-design export-patch <show.json> [carpeta] [--nodes 1,2] [--note "…"]…: patch list as CSV and
    // printable HTML (default: next to the show), plus the check of overlaps, unpatched and universes without a node.
    var rest = Array(args.dropFirst())
    var nodes: Set<Int>?
    var notes: [String] = []
    while let i = rest.firstIndex(where: { $0 == "--nodes" || $0 == "--note" }), i + 1 < rest.count {
        if rest[i] == "--nodes" {
            nodes = Set(rest[i + 1].split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) })
        } else {
            notes.append(rest[i + 1])
        }
        rest.removeSubrange(i...(i + 1))
    }
    guard let path = rest.first else {
        print("Uso: foton-design export-patch <show.json> [carpeta] [--nodes 1,2] [--note \"texto\"]"); exit(1)
    }
    do {
        let showURL = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        let show = try JSONDecoder().decode(Show.self, from: Data(contentsOf: showURL))
        let title = showURL.deletingPathExtension().deletingPathExtension().lastPathComponent
        let folder = rest.count > 1 ? URL(fileURLWithPath: (rest[1] as NSString).expandingTildeInPath) : showURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let urls = try PatchList.write(show, title: title, to: folder, nodes: nodes, notes: notes)
        print("Patch list: \(show.fixtures.count) luminarias\n  \(urls.csv.path)\n  \(urls.html.path)")
        let issues = PatchList.issues(show, nodes: nodes)
        print(issues.isEmpty ? "Revisión: sin problemas." : "Revisión:\n" + issues.map { "  - \($0.message)" }.joined(separator: "\n"))
    } catch {
        print("Error: \(error.localizedDescription)"); exit(1)
    }
    exit(0)
}
if command == "mcp" {
    mcp()
    exit(0)
}
do {
    var request = args.count > 1
        ? (try JSONSerialization.jsonObject(with: Data(args[1].utf8)) as? [String: Any] ?? [:])
        : [:]
    request["op"] = command
    print(Run.text(try Run.call(request, file: file)))
} catch {
    FileHandle.standardError.write(Data("Error: \(error.localizedDescription)\n".utf8))
    exit(1)
}
