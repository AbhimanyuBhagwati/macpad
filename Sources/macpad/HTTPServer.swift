import Foundation
import Network

/// Just enough HTTP to hand the phone the web client.
final class HTTPServer {

    private let listener: NWListener
    private let webRoot: URL
    private let wsPort: UInt16

    init(port: UInt16, webRoot: URL, wsPort: UInt16) throws {
        self.webRoot = webRoot
        self.wsPort = wsPort
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        listener = try NWListener(using: parameters, on: .init(rawValue: port)!)
    }

    func start() {
        listener.newConnectionHandler = { [weak self] connection in
            connection.start(queue: .global(qos: .userInitiated))
            self?.readRequest(on: connection, soFar: Data())
        }
        listener.start(queue: .main)
    }

    private func readRequest(on connection: NWConnection, soFar: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) {
            [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buffer = soFar
            if let data { buffer.append(data) }

            guard error == nil, !buffer.isEmpty else {
                if isComplete || error != nil { connection.cancel() }
                return
            }
            guard let headerEnd = buffer.range(of: Data("\r\n\r\n".utf8)) else {
                if buffer.count < 64 * 1024 { self.readRequest(on: connection, soFar: buffer) }
                else { connection.cancel() }
                return
            }

            let head = String(decoding: buffer[..<headerEnd.lowerBound], as: UTF8.self)
            let target = head.split(separator: "\r\n").first?
                .split(separator: " ").dropFirst().first.map(String.init) ?? "/"
            self.respond(to: target, on: connection)
        }
    }

    private func respond(to target: String, on connection: NWConnection) {
        let path = target.split(separator: "?").first.map(String.init) ?? "/"

        if path == "/config.json" {
            let body = #"{"wsPort":\#(wsPort)}"#
            send(status: "200 OK", type: "application/json", body: Data(body.utf8), on: connection)
            return
        }

        let name = (path == "/" ? "index.html" : String(path.dropFirst()))
        // Keep the server pinned inside the web root.
        let file = webRoot.appendingPathComponent(name).standardizedFileURL
        guard file.path.hasPrefix(webRoot.standardizedFileURL.path),
              let body = try? Data(contentsOf: file) else {
            send(status: "404 Not Found", type: "text/plain", body: Data("not found".utf8),
                 on: connection)
            return
        }
        send(status: "200 OK", type: Self.contentType(for: file.pathExtension),
             body: body, on: connection)
    }

    private func send(status: String, type: String, body: Data, on connection: NWConnection) {
        var head = "HTTP/1.1 \(status)\r\n"
        head += "Content-Type: \(type)\r\n"
        head += "Content-Length: \(body.count)\r\n"
        head += "Cache-Control: no-store\r\n"
        head += "Connection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private static func contentType(for extension: String) -> String {
        switch `extension`.lowercased() {
        case "html": return "text/html; charset=utf-8"
        case "js": return "text/javascript; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "json", "webmanifest": return "application/json"
        case "svg": return "image/svg+xml"
        case "png": return "image/png"
        default: return "application/octet-stream"
        }
    }
}
