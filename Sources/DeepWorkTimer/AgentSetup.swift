import AppKit
import SwiftUI

/// Connects Deep End's MCP server to the agents on this Mac. Each one's config is
/// only touched when you click Connect or Remove in Settings.
@MainActor
enum AgentClient: String, CaseIterable, Identifiable {
    case claudeCode, claudeApp, codex
    nonisolated var id: String { rawValue }

    enum Status: Equatable { case notInstalled, notConnected, connected }

    static let serverName = "deep-end"
    private static let home = FileManager.default.homeDirectoryForCurrentUser

    var name: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .claudeApp: "Claude app"
        case .codex: "Codex"
        }
    }

    var detail: String {
        switch self {
        case .claudeCode: "Terminal and IDEs"
        case .claudeApp: "Chat and Cowork · restart Claude after connecting"
        case .codex: "CLI and app"
        }
    }

    var status: Status {
        switch self {
        case .claudeCode:
            guard Self.claudeCLI != nil else { return .notInstalled }
            let servers = Self.readJSON(Self.home.appendingPathComponent(".claude.json"))?["mcpServers"] as? [String: Any]
            return servers?[Self.serverName] != nil ? .connected : .notConnected
        case .claudeApp:
            guard FileManager.default.fileExists(atPath: Self.claudeAppDir.path) else { return .notInstalled }
            let servers = Self.readJSON(Self.claudeAppConfig)?["mcpServers"] as? [String: Any]
            return servers?[Self.serverName] != nil ? .connected : .notConnected
        case .codex:
            guard FileManager.default.fileExists(atPath: Self.codexDir.path) else { return .notInstalled }
            let toml = (try? String(contentsOf: Self.codexConfig, encoding: .utf8)) ?? ""
            return toml.contains(Self.codexHeader) ? .connected : .notConnected
        }
    }

    /// Adds the server. Returns an error message, or nil on success.
    func connect() -> String? {
        let command = AgentPaths.command.path
        switch self {
        case .claudeCode:
            guard let cli = Self.claudeCLI else { return "Claude Code isn't installed." }
            _ = Self.run(cli, ["mcp", "remove", Self.serverName, "--scope", "user"])
            let (ok, output) = Self.run(cli, ["mcp", "add", "--scope", "user", Self.serverName, "--", command])
            return ok ? nil : "Claude Code said: \(output)"
        case .claudeApp:
            var config = Self.readJSON(Self.claudeAppConfig) ?? [:]
            var servers = config["mcpServers"] as? [String: Any] ?? [:]
            servers[Self.serverName] = ["command": command, "args": [String]()]
            config["mcpServers"] = servers
            return Self.writeJSON(config, to: Self.claudeAppConfig)
        case .codex:
            var toml = Self.removingCodexBlock((try? String(contentsOf: Self.codexConfig, encoding: .utf8)) ?? "")
            if !toml.isEmpty && !toml.hasSuffix("\n") { toml += "\n" }
            toml += "\n\(Self.codexHeader)\ncommand = \(Self.tomlString(command))\n"
            return Self.write(toml, to: Self.codexConfig)
        }
    }

    func disconnect() -> String? {
        switch self {
        case .claudeCode:
            guard let cli = Self.claudeCLI else { return nil }
            let (ok, output) = Self.run(cli, ["mcp", "remove", Self.serverName, "--scope", "user"])
            return ok ? nil : "Claude Code said: \(output)"
        case .claudeApp:
            guard var config = Self.readJSON(Self.claudeAppConfig) else { return nil }
            var servers = config["mcpServers"] as? [String: Any] ?? [:]
            servers[Self.serverName] = nil
            config["mcpServers"] = servers
            return Self.writeJSON(config, to: Self.claudeAppConfig)
        case .codex:
            let toml = (try? String(contentsOf: Self.codexConfig, encoding: .utf8)) ?? ""
            return Self.write(Self.removingCodexBlock(toml), to: Self.codexConfig)
        }
    }

    // MARK: Locations

    private static var claudeCLI: URL? {
        let candidates = [".local/bin/claude", ".claude/local/claude"].map { home.appendingPathComponent($0).path }
            + ["/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }.map(URL.init(fileURLWithPath:))
    }
    private static var claudeAppDir: URL { home.appendingPathComponent("Library/Application Support/Claude") }
    private static var claudeAppConfig: URL { claudeAppDir.appendingPathComponent("claude_desktop_config.json") }
    private static var codexDir: URL { home.appendingPathComponent(".codex") }
    private static var codexConfig: URL { codexDir.appendingPathComponent("config.toml") }
    private static var codexHeader: String { "[mcp_servers.\(serverName)]" }

    // MARK: Helpers

    private static func run(_ executable: URL, _ args: [String]) -> (Bool, String) {
        let process = Process()
        process.executableURL = executable
        process.arguments = args
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do { try process.run() } catch { return (false, error.localizedDescription) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let output = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return (process.terminationStatus == 0, output)
    }

    private static func readJSON(_ url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func writeJSON(_ object: [String: Any], to url: URL) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
              let text = String(data: data, encoding: .utf8) else { return "Couldn't write \(url.lastPathComponent)." }
        return write(text + "\n", to: url)
    }

    /// Writes the file, keeping a one-time backup of what was there before Deep End first touched it.
    private static func write(_ text: String, to url: URL) -> String? {
        let fm = FileManager.default
        let backup = url.appendingPathExtension("before-deep-end")
        if fm.fileExists(atPath: url.path) && !fm.fileExists(atPath: backup.path) {
            try? fm.copyItem(at: url, to: backup)
        }
        do {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
            return nil
        } catch {
            return "Couldn't write \(url.lastPathComponent): \(error.localizedDescription)"
        }
    }

    /// Drops the `[mcp_servers.deep-end]` table (up to the next table header).
    private static func removingCodexBlock(_ toml: String) -> String {
        var out: [Substring] = [], skipping = false
        for line in toml.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[") { skipping = trimmed == codexHeader || trimmed.hasPrefix("[mcp_servers.\(serverName).") }
            if !skipping { out.append(line) }
        }
        var text = out.joined(separator: "\n")
        while text.hasSuffix("\n\n\n") { text.removeLast() }
        return text
    }

    private static func tomlString(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    // MARK: Copyable setup

    static var setupPrompt: String {
        let path = AgentPaths.command.path
        return """
        Connect yourself to Deep End, my focus timer for macOS, so you can control it.

        Deep End ships a local MCP server (stdio transport, no arguments, no environment variables):
        \(path)

        Add it as an MCP server named "\(serverName)" in whichever client you are:
        - Claude Code: claude mcp add --scope user \(serverName) -- "\(path)"
        - Codex: add to ~/.codex/config.toml
          [mcp_servers.\(serverName)]
          command = \(tomlString(path))
        - Claude app (Chat and Cowork): in ~/Library/Application Support/Claude/claude_desktop_config.json add
          "mcpServers": { "\(serverName)": { "command": "\(path)", "args": [] } }
          (keep any other servers), then tell me to restart Claude.
        - Any other MCP client: a stdio server with that command.

        Then call the get_status tool to check it works, and tell me what Deep End is doing.
        """
    }

    static var configJSON: String {
        let path = AgentPaths.command.path.replacingOccurrences(of: "\"", with: "\\\"")
        return """
        {
          "mcpServers": {
            "\(serverName)": { "command": "\(path)", "args": [] }
          }
        }
        """
    }
}

/// Each agent's icon: the real app's when it's installed (the Claude app), otherwise
/// the one bundled in Resources/AgentIcons.
private struct AgentIcon: View {
    let client: AgentClient
    private static var cache: [AgentClient: NSImage] = [:]

    var body: some View {
        Group {
            if client == .codex, let image = Self.image(for: client) {
                // A one-colour mark: drawn in the text colour so it suits light and dark.
                Theme.fill.overlay(
                    Image(nsImage: image).renderingMode(.template).resizable().interpolation(.high)
                        .aspectRatio(contentMode: .fit).foregroundStyle(.primary).padding(4)
                )
            } else if let image = Self.image(for: client) {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
            } else {
                RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.fill)
            }
        }
        .frame(width: 26, height: 26)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .accessibilityHidden(true)
    }

    private static func image(for client: AgentClient) -> NSImage? {
        if let cached = cache[client] { return cached }
        var image: NSImage?
        if client == .claudeApp,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.anthropic.claudefordesktop") {
            image = NSWorkspace.shared.icon(forFile: url.path)
        }
        if image == nil {
            let name = client == .claudeCode ? "claude-code" : client == .claudeApp ? "claude-app" : "codex"
            let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            for folder in [Bundle.main.resourceURL?.appendingPathComponent("AgentIcons"), repo.appendingPathComponent("Resources/AgentIcons")] {
                if let folder, let found = NSImage(contentsOf: folder.appendingPathComponent(name + ".png")) { image = found; break }
            }
        }
        cache[client] = image
        return image
    }
}

/// Settings › AI agents.
struct AgentsSection: View {
    @StateObject private var model = AgentsModel()

    var body: some View {
        Section {
            ForEach(AgentClient.allCases) { client in
                LabeledContent {
                    row(client)
                } label: {
                    HStack(spacing: 10) {
                        AgentIcon(client: client)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(client.name)
                            Text(client.detail).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            HStack {
                Button(model.copied == "prompt" ? "Copied" : "Copy Setup Prompt") { model.copy(AgentClient.setupPrompt, as: "prompt") }
                    .help("Paste into any agent and it connects itself")
                Button(model.copied == "json" ? "Copied" : "Copy JSON Config") { model.copy(AgentClient.configJSON, as: "json") }
                Spacer()
            }
            if let message = model.message {
                Text(message).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("AI agents")
        } footer: {
            Text("Lets Claude, Codex and other agents run Deep End for you: start and end sessions, change what's blocked, read your history, adjust settings. It runs on this Mac only.")
                .foregroundStyle(.secondary)
        }
        .onAppear { model.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.refresh() }
    }

    @ViewBuilder
    private func row(_ client: AgentClient) -> some View {
        switch model.statuses[client] ?? .notInstalled {
        case .notInstalled:
            Text("Not installed").foregroundStyle(.secondary)
        case .notConnected:
            Button("Connect") { model.connect(client) }
        case .connected:
            HStack(spacing: 8) {
                Label("Connected", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                Button("Remove") { model.disconnect(client) }.controlSize(.small)
            }
        }
    }
}

@MainActor
final class AgentsModel: ObservableObject {
    @Published var statuses: [AgentClient: AgentClient.Status] = [:]
    @Published var message: String?
    @Published var copied: String?

    func refresh() {
        statuses = Dictionary(uniqueKeysWithValues: AgentClient.allCases.map { ($0, $0.status) })
    }

    func connect(_ client: AgentClient) {
        AgentPaths.refreshCommandLink()
        message = client.connect()
        refresh()
    }

    func disconnect(_ client: AgentClient) {
        message = client.disconnect()
        refresh()
    }

    func copy(_ text: String, as kind: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = kind
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            if self?.copied == kind { self?.copied = nil }
        }
    }
}
