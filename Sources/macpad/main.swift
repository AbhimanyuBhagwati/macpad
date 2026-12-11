import Foundation

// Line-buffered output: this is a CLI people watch while it runs.
setbuf(stdout, nil)

// MARK: - Arguments

var httpPort: UInt16 = 8080
var webRootOverride: String?

var arguments = Array(CommandLine.arguments.dropFirst())
while let flag = arguments.first {
    arguments.removeFirst()
    switch flag {
    case "--port", "-p":
        if let value = arguments.first, let port = UInt16(value) {
            httpPort = port
            arguments.removeFirst()
        }
    case "--web", "-w":
        webRootOverride = arguments.first
        if !arguments.isEmpty { arguments.removeFirst() }
    case "--help", "-h":
        print("""
        macpad — use an iPhone as a trackpad, keyboard and voice remote for this Mac.

          --port <n>   port for the web client (default 8080; websocket uses n+1)
          --web <dir>  directory holding index.html (default: ./web)
        """)
        exit(0)
    default:
        FileHandler.warn("ignoring unknown argument \(flag)")
    }
}
let wsPort = httpPort + 1

// MARK: - Web root

let webRoot: URL = {
    let candidates: [String] = ([
        webRootOverride,
        ProcessInfo.processInfo.environment["MACPAD_WEB"],
        FileManager.default.currentDirectoryPath + "/web",
        // Project directory baked in at build time — handy while developing.
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // macpad
            .deletingLastPathComponent()   // Sources
            .deletingLastPathComponent()   // project root
            .appendingPathComponent("web").path,
    ] as [String?]).compactMap { $0 }

    for path in candidates
    where FileManager.default.fileExists(atPath: path + "/index.html") {
        return URL(fileURLWithPath: path, isDirectory: true)
    }
    FileHandler.warn("could not find index.html — pass --web <dir>")
    exit(1)
}()

// MARK: - Start

let injector = EventInjector()
let router = CommandRouter(injector: injector)

let socket: WebSocketServer
let web: HTTPServer
do {
    socket = try WebSocketServer(port: wsPort)
    web = try HTTPServer(port: httpPort, webRoot: webRoot, wsPort: wsPort)
} catch {
    FileHandler.warn("could not listen on port \(httpPort)/\(wsPort): \(error)")
    exit(1)
}

socket.onMessage = { text, reply in router.handle(text, reply: reply) }
socket.onClientCountChanged = { count in
    print(count > 0 ? "  • iPhone connected (\(count))" : "  • iPhone disconnected")
}
socket.start()
web.start()

// MARK: - Banner

let addresses = NetworkInfo.localAddresses()
let trusted = EventInjector.isTrusted(prompt: true)

print("""

  macpad is running

""")
if addresses.isEmpty {
    print("  No Wi-Fi address found — connect this Mac to the same network as your iPhone.")
} else {
    print("  On your iPhone, open Safari and go to:\n")
    for address in addresses {
        print("      http://\(address):\(httpPort)")
    }
    print("\n  Then tap Share → Add to Home Screen for a full-screen app.")
}

if !trusted {
    print("""

      ⚠︎  Accessibility permission needed before anything can move.
          System Settings › Privacy & Security › Accessibility
          and switch on the app you launched this from (Terminal, iTerm…).
          Then quit this process and start it again.
    """)
}
print("\n  Ctrl-C to stop.\n")

RunLoop.main.run()

// MARK: - Helpers

enum FileHandler {
    static func warn(_ message: String) {
        FileHandle.standardError.write(Data("macpad: \(message)\n".utf8))
    }
}

enum NetworkInfo {
    /// Non-loopback IPv4 addresses, Wi-Fi/Ethernet first.
    static func localAddresses() -> [String] {
        var addresses: [(name: String, ip: String)] = []
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }

        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let interface = pointer.pointee
            guard interface.ifa_addr.pointee.sa_family == UInt8(AF_INET),
                  (interface.ifa_flags & UInt32(IFF_LOOPBACK)) == 0 else { continue }

            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(interface.ifa_addr, socklen_t(interface.ifa_addr.pointee.sa_len),
                              &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0
            else { continue }
            let name = String(cString: interface.ifa_name)
            let ip = String(cString: host)
            if ip.hasPrefix("169.254") { continue }   // self-assigned
            addresses.append((name, ip))
        }
        let preferred = ["en0", "en1"]
        return addresses
            .sorted { lhs, rhs in
                let l = preferred.firstIndex(of: lhs.name) ?? preferred.count
                let r = preferred.firstIndex(of: rhs.name) ?? preferred.count
                return l < r
            }
            .map(\.ip)
    }
}
