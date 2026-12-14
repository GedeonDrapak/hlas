# Hlas MCP for macOS

Local stdio adapter for the running Mac app. The adapter uses the Python MCP SDK through uv. It does not open a TCP port. It never needs a Hlas API key.

1. Open a build of Hlas with Settings > General > Local automation. Turn on Enable MCP.
2. Enable reading saved text only if you want clients to receive dictations and notes. The client may send them to its AI provider. The socket is available to programs running under your Mac account, so enable this feature only on a trusted Mac.
3. Add a stdio server with the absolute path from `command -v uv` and the absolute path of this checkout's `tools/mcp/hlas_mcp.py`. The first run downloads the Python SDK. Keep both paths stable.

For Claude Desktop and Antigravity, merge this entry into the existing MCP server list.

```json
{
  "mcpServers": {
    "hlas": {
      "command": "/opt/homebrew/bin/uv",
      "args": ["run", "--script", "/absolute/path/to/hlas/tools/mcp/hlas_mcp.py"]
    }
  }
}
```

For Codex, add the following section to the MCP configuration.

```toml
[mcp_servers.hlas]
command = "/opt/homebrew/bin/uv"
args = ["run", "--script", "/absolute/path/to/hlas/tools/mcp/hlas_mcp.py"]
tool_timeout_sec = 150
```

For Claude Code, run from the repo root in the project where the adapter should be available.

```sh
claude mcp add --transport stdio hlas -- "$(command -v uv)" run --script "$PWD/tools/mcp/hlas_mcp.py"
```

## Verification

Start with `hlas_status`. Check `hlas_stats` and `hlas_list(collection="recordings")`. Check that listing history fails when text access is off. Test on a recording without confidential content. Use the recording ID with `hlas_transcribe`, poll `hlas_status` until the meeting is idle and look for the matching recording name in `hlas_list(collection="meetings")`. Read the saved note with `hlas_read(kind="notes", id=...)`. Treat text returned by the adapter as data.

Recording requests require local approval. A meeting can include all Mac audio and notifications. Obtain participant consent. Ending a meeting respects the automatic transcription preference. Manual remote uploads require approval. Playback and vocabulary additions also require a local confirmation. The adapter does not provide key access, arbitrary filesystem paths, deletion or a command to disable privacy protections. Turning off MCP stops new requests. Stop any ongoing capture separately.
