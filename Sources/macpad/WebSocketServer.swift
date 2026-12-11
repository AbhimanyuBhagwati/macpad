import Foundation
import Network

/// WebSocket endpoint the phone streams finger movement over.
/// Network.framework does the handshake and framing for us.
final class WebSocketServer {

    typealias Reply = (String) -> Void

    private let listener: NWListener
    private var connections: [NWConnection] = []
    private let lock = NSLock()

    /// Called on every text frame, with a closure that answers that same phone.
    var onMessage: ((String, @escaping Reply) -> Void)?
    var onClientCountChanged: ((Int) -> Void)?

    init(port: UInt16) throws {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        let options = NWProtocolWebSocket.Options()
        options.autoReplyPing = true
        parameters.defaultProtocolStack.applicationProtocols.insert(options, at: 0)
        listener = try NWListener(using: parameters, on: .init(rawValue: port)!)
    }

    func start() {
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: self.add(connection)
                case .failed, .cancelled: self.remove(connection)
                default: break
                }
            }
            connection.start(queue: .global(qos: .userInteractive))
            self.receive(on: connection)
        }
        listener.start(queue: .main)
    }

    private func receive(on connection: NWConnection) {
        connection.receiveMessage { [weak self] data, context, _, error in
            guard let self else { return }
            if error != nil {
                self.remove(connection)
                connection.cancel()
                return
            }
            let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition)
                as? NWProtocolWebSocket.Metadata

            switch metadata?.opcode {
            case .text:
                if let data, let text = String(data: data, encoding: .utf8) {
                    self.onMessage?(text) { reply in self.send(reply, to: connection) }
                }
            case .close:
                self.remove(connection)
                connection.cancel()
                return
            default:
                break
            }
            self.receive(on: connection)
        }
    }

    func send(_ text: String, to connection: NWConnection) {
        let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "text", metadata: [metadata])
        connection.send(content: Data(text.utf8), contentContext: context,
                        isComplete: true, completion: .contentProcessed { _ in })
    }

    private func add(_ connection: NWConnection) {
        lock.lock()
        connections.append(connection)
        let count = connections.count
        lock.unlock()
        onClientCountChanged?(count)
    }

    private func remove(_ connection: NWConnection) {
        lock.lock()
        let before = connections.count
        connections.removeAll { $0 === connection }
        let count = connections.count
        lock.unlock()
        if before != count { onClientCountChanged?(count) }
    }
}
