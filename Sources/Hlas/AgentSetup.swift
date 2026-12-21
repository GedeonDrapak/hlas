import AppKit
import SwiftUI

enum AgentClient: String, CaseIterable {
    case claude = "Claude Code"
    case codex = "Codex"
    case antigravity = "Antigravity"

    var relativePath: String {
        switch self {
        case .claude: ".claude.json"
        case .codex: ".codex/config.toml"
        case .antigravity: ".gemini/config/mcp_config.json"
        }
    }

    /// Keep client setup separate from runtime permissions. Never execute
    /// another client's config or replace an existing server entry.
    func connect(home: URL, binary: String) throws -> Bool {
        let file = home.appendingPathComponent(relativePath)
        let fm = FileManager.default
        let existed = fm.fileExists(atPath: file.path)
        if !existed && !fm.fileExists(atPath: file.deletingLastPathComponent().path) {
            throw LocalControl.Failure("Open " + rawValue + " once, then try again.")
        }
        if existed {
            let info = try fm.attributesOfItem(atPath: file.path)
            guard info[.type] as? FileAttributeType == .typeRegular else {
                throw LocalControl.Failure("Use manual setup for linked configuration files.")
            }
        }
        let original = existed ? try Data(contentsOf: file) : Data()
        let updated: Data
        if self == .codex {
            guard var text = String(data: original, encoding: .utf8) else { throw LocalControl.Failure("Invalid TOML encoding.") }
            let compact = text.filter { !$0.isWhitespace && $0 != "\"" && $0 != "'" }
            if compact.contains("[mcp_servers.hlas]") || compact.contains("mcp_servers.hlas.") { return false }
            guard !compact.contains("mcp_servers=") else { throw LocalControl.Failure("Use manual setup for inline MCP tables.") }
            let command = String(decoding: try JSONEncoder().encode(binary), as: UTF8.self).replacingOccurrences(of: "\\/", with: "/")
            text += "\n[mcp_servers.hlas]\ncommand = " + command + "\nargs = [\"--mcp\"]\ntool_timeout_sec = 150\n"
            updated = Data(text.utf8)
        } else {
            var object = [String: Any]()
            if existed {
                guard let parsed = try JSONSerialization.jsonObject(with: original) as? [String: Any] else {
                    throw LocalControl.Failure("Invalid client configuration.")
                }
                object = parsed
            }
            guard var servers = (object["mcpServers"] ?? [String: Any]()) as? [String: Any] else {
                throw LocalControl.Failure("Unrecognized server list.")
            }
            guard servers["hlas"] == nil else { return false }
            servers["hlas"] = ["command": binary, "args": ["--mcp"]] as [String: Any]
            object["mcpServers"] = servers
            updated = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .withoutEscapingSlashes])
        }
        let stage = file.deletingLastPathComponent().appendingPathComponent(".hlas-" + UUID().uuidString)
        defer { try? fm.removeItem(at: stage) }
        guard fm.createFile(atPath: stage.path, contents: updated, attributes: [.posixPermissions: 0o600]) else {
            throw LocalControl.Failure("Unable to stage client configuration.")
        }
        if existed {
            guard try Data(contentsOf: file) == original else { throw LocalControl.Failure("Configuration changed. Try again.") }
            _ = try fm.replaceItemAt(file, withItemAt: stage, options: .usingNewMetadataOnly)
        } else { try fm.moveItem(at: stage, to: file) }
        return true
    }
}

struct AgentSetup: View {
    @ObservedObject private var control = LocalControl.shared
    @AppStorage("mcpAllowText") private var allowText = false
    @State private var note = ""
    var body: some View {
        Section("AI agents · MCP") {
            Toggle("Enable local control", isOn: Binding(get: { control.enabled }, set: { control.setEnabled($0) }))
            Text("Apps on this Mac can control Hlas. Starting a recording, sending audio and the first reading of your text need your confirmation.").foregroundStyle(DS.fg2)
            Toggle("Allow reading transcripts and meeting notes", isOn: $allowText)
            Text("Connected agents may share text with their AI provider. Switch this off for controls only.").foregroundStyle(DS.fg2)
            if control.enabled {
                ForEach(AgentClient.allCases, id: \.self) { client in
                    HStack {
                        Text(client.rawValue)
                        Spacer()
                        Button("Connect") {
                            guard let path = Bundle.main.executablePath, path == "/Applications/Hlas.app/Contents/MacOS/Hlas" else {
                                note = L("Install Hlas in Applications before connecting.")
                                return
                            }
                            do {
                                let added = try client.connect(home: FileManager.default.homeDirectoryForCurrentUser, binary: path)
                                note = added ? L("Added to %@. Restart the client and ask for hlas_status.", client.rawValue) :
                                    L("An entry for Hlas already exists in %@. It was left unchanged.", client.rawValue)
                            } catch { note = error.localizedDescription }
                        }
                    }
                }
                Text("Connect adds Hlas to that client’s user configuration. Try asking “What meetings did I record today?”")
                    .font(.callout).foregroundStyle(DS.fg2)
                if !note.isEmpty { Text(L(note)).textSelection(.enabled) }
            }
            if !control.error.isEmpty { Text(L(control.error)).foregroundStyle(DS.destructive) }
        }
    }
}
