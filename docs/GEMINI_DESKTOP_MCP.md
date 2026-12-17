# Gemini Desktop MCP Registration

JTS Terminal 2.0 supports the macOS **Gemini Desktop** application
(`Gemini.app`, `com.google.GeminiMacOS`) over standard **stdio MCP** in the
**non-sandboxed GitHub Releases Direct edition**
([Editions & Download](../README.md#editions--download版本选择与下载)).

## Why Direct Edition (Non-Sandboxed) Is Required

Gemini Desktop launches every local stdio MCP server inside macOS
`/usr/bin/sandbox-exec`. Because the Mac App Store (and sandboxed Debug) builds
of `JTS Terminal.app` are signed with macOS App Sandbox
(`com.apple.security.app-sandbox`), macOS terminates nested sandbox
initialization immediately with `SIGTRAP` (exit code `133`) before the process
starts.

Starting in **Build 13**, JTS Terminal no longer hosts a local Streamable HTTP
MCP server. All MCP clients use stdio uniformly so that:

- **Gemini Desktop** and **Antigravity 2.0** share the exact same stdio
  `mcpServers.jts-terminal` entry in `~/.gemini/config/mcp_config.json` without
  overwriting each other with incompatible transports, ports, or Bearer tokens.
- No extra loopback HTTP port, Bearer token, or always-on HTTP server is
  exposed or required.

On sandboxed builds, **Gemini Desktop** is marked **Direct Edition Only** and
will not overwrite `~/.gemini/config/mcp_config.json`. **Antigravity**,
**Claude Desktop**, **Claude CLI**, **Cursor**, **Codex Desktop**, **Codex CLI**,
**Grok CLI**, and **DeepSeek Harness** continue to work over stdio on both the
Mac App Store and GitHub Direct editions.

## Shared Configuration File

Gemini Desktop and Antigravity 2.0 both read:

```
~/.gemini/config/mcp_config.json
```

JTS Terminal merges only the `mcpServers.jts-terminal` entry, preserving
unrelated servers such as `colab-mcp` and saving a backup copy as
`mcp_config.json.jts-terminal-backup`. If a legacy HTTP `jts-terminal` entry is
present, JTS Terminal redacts any existing `Authorization` header in the
confirmation preview and strips `url`, `serverUrl`, `httpUrl`, and
`headers.Authorization` automatically when saving the stdio entry.

The written entry has the form:

```json
{
  "mcpServers": {
    "jts-terminal": {
      "args": [
        "--mcp",
        "--mcp-client-registration",
        "<registration-uuid>"
      ],
      "command": "/Applications/JTS Terminal.app/Contents/MacOS/JTS Terminal"
    }
  }
}
```

## Setup (GitHub Releases Direct Edition)

1. Install and launch the non-sandboxed **JTS Terminal Direct** edition (verify
   `JTS Terminal > About JTS Terminal` shows `Direct (Full Local Access)`).
2. Enable **AI / MCP Access** on the SSH or Local Shell profiles you want Gemini
   to access (`Server Properties > AI / MCP Access`).
3. Open the top-level **MCP** menu (or **Settings > MCP**) and choose
   **Configure Gemini Desktop** (or **Configure Antigravity** — both share the
   same `~/.gemini/config/mcp_config.json` stdio entry).
4. Review the preview diff and confirm. JTS Terminal writes the stdio entry with
   `0600` owner-only permissions and enables **Terminal Bridge**.
5. Fully quit (`⌘Q`) and reopen **Gemini Desktop** so it reloads
   `mcp_config.json`.
6. If Gemini Desktop's `/usr/bin/sandbox-exec` profile restricts access to JTS
   Terminal's data directory (`~/Library/Application Support/JTS Terminal/`),
   SSH keys, or `TerminalMCPBridge` socket, enable **Full File Access** for
   `jts-terminal` under **Customize > Connectors** (if adding manually via
   **Connectors > + Custom > Local**, paste the `command` and `args` shown in
   the registration preview and enable **Full File Access**).
7. Mention `@jts-terminal` in chat or use Task mode.

## Troubleshooting

- **Gemini Desktop shows "Direct Edition Only" in JTS Terminal**: you are
  running a sandboxed build (Mac App Store or sandboxed Debug). Switch to the
  non-sandboxed GitHub Releases Direct edition to connect Gemini Desktop.
- **Migrating from an older HTTP `jts-terminal` entry**: open **Settings > MCP**
  and click **Update** on **Antigravity** or **Gemini Desktop**. Existing
  `mcp-client-registrations-v1.json` records with legacy `bearerToken` fields
  remain readable and drop the field on the next update.
- **Gemini Desktop fails to read servers or connect over SSH**: confirm
  `JTS Terminal.app` is the non-sandboxed Direct edition and enable **Full File
  Access** for `jts-terminal` in Gemini Desktop's Connectors settings.
- **Revoking access**: choose **Remove Registration…** for **Gemini Desktop** or
  **Antigravity** (note that removing it clears the shared
  `~/.gemini/config/mcp_config.json` entry for both clients).
