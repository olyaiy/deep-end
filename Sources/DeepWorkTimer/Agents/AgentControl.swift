import AppKit
import Darwin

// Lets AI agents (Claude Code, the Claude app, Codex, any MCP client) run Deep End.
//
//   agent ──stdio──▶ deepend-mcp (this binary, see MCPBridge) ──Unix socket──▶ AgentControlServer
//
// The bridge only relays lines; the app answers the whole protocol, so the tool list
// and every handler live in one place. The socket sits in the user's Application
// Support folder with 0600 permissions and only answers processes running as the
// same user. Nothing listens on the network.

enum AgentPaths {
    static let bridgeName = "deepend-mcp"
    static var support: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Deep End", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    static var socket: URL { support.appendingPathComponent("control.sock") }
    /// A stable path agents are configured with. It points at the bridge inside
    /// whichever copy of the app ran last, so configs survive the app moving.
    static var command: URL { support.appendingPathComponent(bridgeName) }
    static var bundledBridge: URL { Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/\(bridgeName)") }

    static func refreshCommandLink() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: bundledBridge.path),
              (try? fm.destinationOfSymbolicLink(atPath: command.path)) != bundledBridge.path else { return }
        try? fm.removeItem(at: command)
        try? fm.createSymbolicLink(at: command, withDestinationURL: bundledBridge)
    }
}

/// A Unix-domain stream socket carrying newline-delimited messages.
struct LineSocket {
    let fd: Int32
    private var buffer = Data()

    init(fd: Int32) { self.fd = fd }

    private static func address(_ path: String) -> sockaddr_un? {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: bytes); $0[bytes.count] = 0 }
        return addr
    }

    private static func with(_ path: String, _ body: (Int32, UnsafePointer<sockaddr>) -> Int32) -> Int32? {
        guard var addr = address(path) else { return nil }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        let ok = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body(fd, $0) } }
        if ok != 0 { close(fd); return nil }
        return fd
    }

    static func listen(path: String) -> Int32? {
        unlink(path)
        let fd = with(path) { fd, addr in bind(fd, addr, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0 ? Darwin.listen(fd, 16) : -1 }
        if fd != nil { chmod(path, 0o600) }
        return fd
    }

    static func connect(path: String) -> LineSocket? {
        guard let fd = with(path, { Darwin.connect($0, $1, socklen_t(MemoryLayout<sockaddr_un>.size)) }) else { return nil }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        return LineSocket(fd: fd)
    }

    func write(_ line: Data) -> Bool {
        (line + [0x0A]).withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let n = Darwin.write(fd, raw.baseAddress! + offset, raw.count - offset)
                if n <= 0 { if errno == EINTR { continue }; return false }
                offset += n
            }
            return true
        }
    }

    mutating func readLine() -> Data? {
        var chunk = [UInt8](repeating: 0, count: 65536)
        while true {
            if let nl = buffer.firstIndex(of: 0x0A) {
                defer { buffer.removeSubrange(buffer.startIndex...nl) }
                return Data(buffer[buffer.startIndex..<nl])
            }
            let n = read(fd, &chunk, chunk.count)
            if n <= 0 { if n < 0 && errno == EINTR { continue }; return nil }
            buffer.append(chunk, count: n)
        }
    }
}

// MARK: The app's side

enum AgentControlServer {
    static func start() {
        guard let listener = LineSocket.listen(path: AgentPaths.socket.path) else { return }
        Thread {
            while true {
                let client = accept(listener, nil, nil)
                if client < 0 { if errno == EINTR { continue } else { return } }
                // Only the same user may drive the app.
                var uid = uid_t(), gid = gid_t()
                guard getpeereid(client, &uid, &gid) == 0, uid == getuid() else { close(client); continue }
                Thread { serve(LineSocket(fd: client)) }.start()
            }
        }.start()
    }

    private static func serve(_ socket: LineSocket) {
        var socket = socket
        defer { close(socket.fd) }
        while let line = socket.readLine() {
            guard !line.isEmpty, let reply = DispatchQueue.main.sync(execute: { MainActor.assumeIsolated { AgentTools.handle(line) } }) else { continue }
            guard socket.write(reply) else { return }
        }
    }
}

// MARK: The bridge agents launch

/// `deepend-mcp`: the MCP server agents run (stdio, newline-delimited JSON-RPC).
/// It relays each request to the running app, starting it in the background if
/// needed. Logs go to stderr; stdout carries nothing but protocol messages.
enum MCPBridge {
    static func run() -> Never {
        setvbuf(stdout, nil, _IONBF, 0)
        var app: LineSocket?
        while let raw = Swift.readLine(strippingNewline: true) {
            let text = raw.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { continue }
            let line = Data(text.utf8)
            guard let message = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else {
                reply(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]])
                continue
            }
            guard let id = message["id"] else { continue }  // a notification: nothing to answer
            var answer: Data?
            for attempt in 0..<2 where answer == nil {  // reconnect once if the app restarted
                if app == nil { app = connect() }
                if app?.write(line) == true { answer = app?.readLine() }
                if answer == nil, let fd = app?.fd {
                    log("lost the connection to Deep End" + (attempt == 0 ? "; reconnecting" : ""))
                    close(fd)
                    app = nil
                }
            }
            if let answer {
                FileHandle.standardOutput.write(answer + [0x0A])
            } else {
                reply(["jsonrpc": "2.0", "id": id, "error": ["code": -32000, "message": "Deep End isn't running and couldn't be started. Open Deep End (it lives in the menu bar) and try again."]])
            }
        }
        exit(0)
    }

    private static func log(_ message: String) { FileHandle.standardError.write(Data(("deepend-mcp: " + message + "\n").utf8)) }

    private static func reply(_ object: [String: Any]) {
        if let data = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]) { FileHandle.standardOutput.write(data + [0x0A]) }
    }

    /// Connects, starting Deep End in the background if it isn't running.
    private static func connect() -> LineSocket? {
        let path = AgentPaths.socket.path
        if let socket = LineSocket.connect(path: path) { return socket }
        log("Deep End isn't running; starting it")
        // The app bundle this binary lives in (through the stable symlink), else by bundle id.
        var args = ["-g", "-b", "com.olyaiy.DeepWorkTimer", "--args", "--from-agent"]
        let exe = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        let app = exe.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        if app.pathExtension == "app" { args = ["-g", "-a", app.path, "--args", "--from-agent"] }
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = args
        try? open.run()
        open.waitUntilExit()
        for _ in 0..<50 {
            usleep(200_000)
            if let socket = LineSocket.connect(path: path) { return socket }
        }
        return nil
    }
}
