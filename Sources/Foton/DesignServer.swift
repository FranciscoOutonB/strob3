import Foundation
import FotonCore
import Network

/// Local design API for `foton-design` (MCP server / CLI): `POST /design` with a DesignOps request.
/// Listens on loopback only; every change is one undo step in the open show.
@MainActor
final class DesignServer {
    static let defaultPort: UInt16 = 47811
    weak var controller: ShowController?
    private var listener: NWListener?
    /// Required in `X-Design-Token`; nil if it couldn't be created, and then every request is refused.
    private var token: String?
    /// Why the API isn't available, for the UI.
    private(set) var error: String?

    func start() {
        let port = UInt16(UserDefaults.standard.integer(forKey: "designPort")).nonZero ?? Self.defaultPort
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!)
        do {
            token = try DesignToken.ensure()
        } catch {
            self.error = "No se pudo crear la clave del API de diseño"
            return
        }
        guard let l = try? NWListener(using: params) else {
            error = "El puerto \(port) del API de diseño está ocupado"
            return
        }
        l.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in self?.serve(connection) }
        }
        l.start(queue: .main)
        listener = l
    }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: .main)
        receive(connection, buffer: Data())
    }

    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, done, error in
            Task { @MainActor in
                guard let self else { return }
                var buffer = buffer
                if let data { buffer.append(data) }
                if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                    let head = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
                    guard let length = Self.contentLength(head) else {
                        connection.send(content: Self.http(400, ["error": "Content-Length inválido"]),
                                        completion: .contentProcessed { _ in connection.cancel() })
                        return
                    }
                    let body = buffer[end.upperBound...]
                    if body.count >= length {
                        let response = self.respond(head: head, body: Data(body.prefix(length)))
                        connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
                        return
                    }
                }
                if done || error != nil || buffer.count > 4_000_000 {
                    connection.cancel()
                } else {
                    self.receive(connection, buffer: buffer)
                }
            }
        }
    }

    /// Request headers, lowercased names. A header line without a colon is skipped.
    static func headers(_ head: String) -> [String: String] {
        var out: [String: String] = [:]
        for line in head.split(separator: "\r\n").dropFirst() {
            let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { continue }
            out[parts[0].trimmingCharacters(in: .whitespaces).lowercased()] = parts[1].trimmingCharacters(in: .whitespaces)
        }
        return out
    }

    /// 0 when absent; nil when present but not a sane length (empty, negative, over 4 MB).
    static func contentLength(_ head: String) -> Int? {
        guard let value = headers(head)["content-length"] else { return 0 }
        guard let n = Int(value), (0...4_000_000).contains(n) else { return nil }
        return n
    }

    /// Only local tools may call this API, never a web page. Browsers always send `Origin` on a cross-site POST,
    /// can't send `Content-Type: application/json` without a CORS preflight we never answer, and a DNS-rebinding
    /// page shows up with its own host name in `Host`.
    static func isLocalTool(_ head: String) -> Bool {
        let h = headers(head)
        guard h["origin"] == nil, h["content-type"]?.lowercased().hasPrefix("application/json") == true else { return false }
        guard let host = h["host"] else { return true } // HTTP/1.0 clients
        let name = host.split(separator: ":").first.map { $0.lowercased() } ?? ""
        return name == "127.0.0.1" || name == "localhost"
    }

    private func respond(head: String, body: Data) -> Data {
        let line = head.split(separator: "\r\n").first ?? ""
        guard line.hasPrefix("POST /design") else {
            return Self.http(404, ["error": "Usa POST /design"])
        }
        guard Self.isLocalTool(head) else {
            return Self.http(403, ["error": "Solo herramientas locales (Content-Type: application/json, sin Origin)"])
        }
        guard let token, DesignToken.matches(Self.headers(head)["x-design-token"], token) else {
            return Self.http(401, ["error": "Falta la clave del API de diseño (\(DesignToken.url.path))"])
        }
        guard let request = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            return Self.http(400, ["error": "El cuerpo debe ser un objeto JSON con \"op\""])
        }
        guard let controller else { return Self.http(500, ["error": "STROB3 no está listo"]) }
        do {
            return Self.http(200, try controller.applyDesign(request))
        } catch {
            return Self.http(400, ["error": error.localizedDescription])
        }
    }

    private static func http(_ status: Int, _ json: [String: Any]) -> Data {
        let body = (try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])) ?? Data("{}".utf8)
        let reason = [200: "OK", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found"][status] ?? "Error"
        var out = Data("HTTP/1.1 \(status) \(reason)\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8)
        out.append(body)
        return out
    }
}

private extension UInt16 {
    var nonZero: UInt16? { self == 0 ? nil : self }
}
