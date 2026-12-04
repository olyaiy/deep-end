import Foundation
import Darwin

// deepend-mcp: the MCP server agents launch (stdio, newline-delimited JSON-RPC).
//
// It answers the handshake itself and forwards `tools/list` and `tools/call` to
// the running Deep End app over its private Unix socket (see AgentControl.swift),
// starting the app in the background if it isn't running. Logs go to stderr only:
// stdout carries nothing but protocol messages.

let supportedVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]
let socketPath = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("Deep End/control.sock").path
let instructions = """
Deep End is the user's focus timer for macOS. A focus session counts down, blocks \
distracting websites, and can turn on a Focus mode and a calm wallpaper; breaks \
follow sessions, and focus time is logged against a daily goal. Call get_status \
first to see what's happening. Don't start, end, pause or extend a session unless \
the user asks for it: an unexpected change interrupts their focus.
"""

func log(_ message: String) {
    FileHandle.standardError.write(("deepend-mcp: " + message + "\n").data(using: .utf8)!)
}

func send(_ object: [String: Any]) {
    guard var data = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]) else { return }
    data.append(0x0A)
    FileHandle.standardOutput.write(data)
}

func sendRaw(_ line: Data) {
    var data = line
    data.append(0x0A)
    FileHandle.standardOutput.write(data)
}

func error(_ id: Any, _ code: Int, _ message: String) {
    send(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]])
}

// MARK: Connection to the app

final class AppConnection {
    private var fd: Int32 = -1
    private var buffer = Data()

    private func connect() -> Bool {
        let s = socket(AF_UNIX, SOCK_STREAM, 0)
        guard s >= 0 else { return false }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(socketPath.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { close(s); return false }
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: bytes); $0[bytes.count] = 0 }
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(s, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard ok == 0 else { close(s); return false }
        var on: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        fd = s
        buffer.removeAll()
        return true
    }

    private func disconnect() {
        if fd >= 0 { close(fd) }
        fd = -1
    }

    /// Connects, starting Deep End in the background if it isn't running.
    private func ensureConnected() -> Bool {
        if fd >= 0 { return true }
        if connect() { return true }
        log("Deep End isn't running; starting it")
        launchApp()
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            usleep(200_000)
            if connect() { return true }
        }
        return false
    }

    /// The app bundle this binary lives in (through the stable symlink), else by bundle id.
    private func launchApp() {
        var args = ["-g", "-b", "com.olyaiy.DeepWorkTimer", "--args", "--from-agent"]
        if let exe = Bundle.main.executablePath ?? CommandLine.arguments.first,
           let real = realpath(exe, nil) {
            let path = URL(fileURLWithPath: String(cString: real))
            free(real)
            let app = path.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            if app.pathExtension == "app" { args = ["-g", "-a", app.path, "--args", "--from-agent"] }
        }
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = args
        open.standardOutput = FileHandle.nullDevice
        open.standardError = FileHandle.nullDevice
        try? open.run()
        open.waitUntilExit()
    }

    /// Sends one request line and returns the reply line. Reconnects once if the app restarted.
    func request(_ line: Data) -> Data? {
        for attempt in 0..<2 {
            guard ensureConnected() else { return nil }
            if write(line + Data([0x0A])), let reply = readLine() { return reply }
            log("lost the connection to Deep End" + (attempt == 0 ? "; reconnecting" : ""))
            disconnect()
        }
        return nil
    }

    private func write(_ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let n = Darwin.write(fd, raw.baseAddress! + offset, raw.count - offset)
                if n <= 0 { if errno == EINTR { continue }; return false }
                offset += n
            }
            return true
        }
    }

    private func readLine() -> Data? {
        var chunk = [UInt8](repeating: 0, count: 65536)
        while true {
            if let nl = buffer.firstIndex(of: 0x0A) {
                let line = Data(buffer[buffer.startIndex..<nl])
                buffer.removeSubrange(buffer.startIndex...nl)
                return line
            }
            let n = read(fd, &chunk, chunk.count)
            if n <= 0 { if n < 0 && errno == EINTR { continue }; return nil }
            buffer.append(chunk, count: n)
        }
    }
}

// MARK: Main loop

let app = AppConnection()
let version = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0"
setvbuf(stdout, nil, _IONBF, 0)

while let raw = readLine(strippingNewline: true) {
    let text = raw.trimmingCharacters(in: .whitespaces)
    guard !text.isEmpty, let data = text.data(using: .utf8) else { continue }
    guard let message = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
        error(NSNull(), -32700, "Parse error")
        continue
    }
    let method = message["method"] as? String ?? ""
    guard let id = message["id"] else { continue } // a notification: nothing to answer

    switch method {
    case "initialize":
        let asked = (message["params"] as? [String: Any])?["protocolVersion"] as? String ?? ""
        send(["jsonrpc": "2.0", "id": id, "result": [
            "protocolVersion": supportedVersions.contains(asked) ? asked : supportedVersions[0],
            "capabilities": ["tools": ["listChanged": false]],
            "serverInfo": ["name": "deep-end", "title": "Deep End", "version": version],
            "instructions": instructions,
        ] as [String: Any]])
    case "ping":
        send(["jsonrpc": "2.0", "id": id, "result": [String: Any]()])
    case "tools/list", "tools/call":
        if let reply = app.request(data) {
            sendRaw(reply)
        } else {
            error(id, -32000, "Deep End isn't running and couldn't be started. Open Deep End (it lives in the menu bar) and try again.")
        }
    default:
        error(id, -32601, "Method not found: \(method)")
    }
}
