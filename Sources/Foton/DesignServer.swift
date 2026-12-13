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

    func start() {
        let port = UInt16(UserDefaults.standard.integer(forKey: "designPort")).nonZero ?? Self.defaultPort
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!)
        guard let l = try? NWListener(using: params) else { return }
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
                    let length = head.split(separator: "\r\n")
                        .first { $0.lowercased().hasPrefix("content-length:") }
                        .flatMap { Int($0.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)) } ?? 0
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

    private func respond(head: String, body: Data) -> Data {
        let line = head.split(separator: "\r\n").first ?? ""
        guard line.hasPrefix("POST /design") else {
            return Self.http(404, ["error": "Usa POST /design"])
        }
        guard let request = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            return Self.http(400, ["error": "El cuerpo debe ser un objeto JSON con \"op\""])
        }
        guard let controller else { return Self.http(500, ["error": "Foton no está listo"]) }
        do {
            return Self.http(200, try controller.applyDesign(request))
        } catch {
            return Self.http(400, ["error": error.localizedDescription])
        }
    }

    private static func http(_ status: Int, _ json: [String: Any]) -> Data {
        let body = (try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])) ?? Data("{}".utf8)
        let reason = [200: "OK", 400: "Bad Request", 404: "Not Found"][status] ?? "Error"
        var out = Data("HTTP/1.1 \(status) \(reason)\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8)
        out.append(body)
        return out
    }
}

private extension UInt16 {
    var nonZero: UInt16? { self == 0 ? nil : self }
}
