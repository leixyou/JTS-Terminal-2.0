# JTS Terminal Privacy Policy

**Last updated:** December 13, 2026

This privacy policy covers **JTS Terminal** for macOS and iOS, including SSH, SFTP, SCP, port-forwarding tunnels, Local Shell, native RDP, optional Windows Companion and Mac Companion integrations, optional user-configured Relay Stations, and optional Model Context Protocol (MCP) AI client integrations. Features described below apply only when available on your platform and explicitly enabled or used by you.

---

## 1. Data Collected by the Developer

JTS Terminal is a local-first remote administration app. The developer does **not** automatically collect personal data from the app, does **not** operate a JTS user account service, and does **not** include third-party analytics, crash-reporting, or advertising SDKs.

- **Tracking:** JTS Terminal does not track you across apps or websites and does not access the advertising identifier (IDFA).
- **No developer-operated cloud storage:** Server profiles, credentials, command history, grants, and audit metadata remain locally on your device.
- **External destinations you choose:** Your own remote servers, any Relay Station you explicitly configure, and any AI client you explicitly register receive the data needed to perform the actions you initiate, as detailed below.

---

## 2. Data Stored Locally on Your Device

- **Profiles and workspace state:** Saved server profiles, host addresses, usernames, ports, tunnel definitions, command history, macros, certificate trust pins, AI access grants, and audit metadata are stored locally in the app's private container.
- **Credentials and keys:**
  - On macOS, saved SSH passwords, RDP passwords, and optional separate AI `sudo` passwords are encrypted with AES-256-GCM inside a local SQLite credential vault whose RSA-OAEP-SHA256 master private key is stored in macOS Keychain. Passwords are never written to preferences, logs, audit records, or exported profiles.
  - On iOS, saved SSH passwords and private keys are stored in the iOS Keychain (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`).
  - Companion pairing private keys are stored separately in Keychain on macOS and protected with DPAPI on Windows.
  - SSH identity files remain at the locations you explicitly authorize via system file dialogs.
- **Local file transfers:** Files you upload, download, export, or open for editing use `~/Downloads` (macOS default folder entitlement) or additional folders you explicitly authorize in **Settings > MCP > Local Transfer Folders** (or via macOS/iOS system file pickers).

---

## 3. Direct Connections, RDP, Mac Desktop, and Optional Relay Stations

- **SSH, SFTP, SCP, tunnels, and direct RDP:** JTS Terminal connects directly to the host addresses and ports you explicitly configure. On macOS and iOS, Local Network permission is used solely to reach local-network hosts you save or open; JTS Terminal does not scan or browse your local network.
- **Windows Companion (optional):** Downloaded separately by you from [GitHub Releases](https://github.com/leixyou/JTS-Terminal-2.0/releases) and installed on your own Windows PC. It communicates over an encrypted RDP Dynamic Virtual Channel or an enrolled Relay Station after explicit device fingerprint pairing confirmation.
- **Mac Desktop and JTS Mac Companion (optional):** Lets you view and control another Mac you own, either directly over LAN/VPN or through standard macOS Screen Sharing bridged over a short-lived `127.0.0.1` loopback port. Pairing requires explicit confirmation and device key verification on both Macs.
- **Relay Stations (optional, user-configured):** If you add a Relay Station URL in **Settings > Relay Stations**, JTS Terminal sends encrypted traffic to that relay host so your Mac can reach paired Companion devices across networks.
  - The relay carries encrypted ciphertext; endpoint authentication and confidentiality are protected by pinned mutual TLS between your paired devices.
  - Because Relay Stations are configured by you (including self-hosted relays), the operator of the relay host you choose can observe transport-level metadata such as connection timestamps and IP addresses under that operator's policies.

---

## 4. Optional MCP and Third-Party AI Processing

MCP access is **off by default** for every server and device profile.

- **Supported clients:** JTS Terminal can register itself with local AI clients you choose (Claude Desktop, Claude CLI, Cursor, Codex Desktop, Codex CLI, Grok CLI, Gemini Desktop, Antigravity, and DeepSeek Harness).
  - Stdio clients launch JTS Terminal locally with a per-configuration opaque registration identity.
  - **Gemini Desktop** (sharing `~/.gemini/config/mcp_config.json` with Antigravity 2.0) connects over a strictly loopback-only (`127.0.0.1`) Streamable HTTP server hosted inside the running JTS Terminal app, authenticated with a per-registration 256-bit Bearer token (`0600` private permissions, cross-origin and non-loopback requests rejected).
- **Data shared with registered AI clients:** Only after you explicitly enable **AI / MCP Access** on a specific profile (and, where applicable, enable pane control or opt-in SSH AI `sudo`) can a registered AI client receive data from that target. Depending on the capabilities you enable, this may include target metadata, terminal and command output, file names and file contents, and Windows/Mac desktop screenshots.
- **Third-party AI provider handling:** Once data is returned to an AI client you registered, that AI client may transmit it to its AI model provider (for example, Anthropic, OpenAI, Google, xAI, Cursor, or DeepSeek) for processing under that provider's privacy policy, retention schedule, and training settings. JTS Terminal does not control or delete copies already transmitted to third-party AI providers.
- **Opt-in SSH AI `sudo`:** Disabled by default per SSH profile. When explicitly enabled, `jts_sudo_exec` reads the saved separate `sudo` password (or falls back to the saved SSH password) from the local encrypted vault and sends it exclusively to the remote SSH `sudo -S` stdin channel; it is never included in logs, audit records, terminal transcripts, or MCP tool responses.
- **Revocation:** You can disable MCP per profile, revoke persistent grants in **AI Access**, remove client registrations from the **MCP** menu or **Settings > MCP**, or turn off the **Local HTTP MCP Server** and **Terminal Bridge** switches at any time.

---

## 5. Clipboard Handling

Manual RDP can synchronize plain-text clipboard contents (up to 4 MiB) between your Mac and Windows host; this can be turned off per RDP profile. Clipboard contents are paused before AI desktop control starts and are never exposed to MCP tools, saved in profiles, or recorded in audit logs.

---

## 6. Local Audit Records and Retention

When MCP is used, JTS Terminal writes local audit metadata (timestamp, client label/registration suffix, target identifier, action category, capability scope, result code, duration, and grant lifecycle events). Audit records **never** include screenshots, passwords, private keys, Bearer tokens, clipboard text, typed input, file contents, or full commands.

Audit records expire automatically after 30 days by default and can be inspected, exported, or cleared at any time inside the app.

---

## 7. Data Deletion and Your Choices

Because JTS Terminal stores your data locally and does not maintain user accounts on developer servers, you remain in direct control of deletion:

- Delete individual server profiles, saved passwords, SSH key authorizations, Companion pairings, Relay Stations, or saved transfer folders inside the app.
- Clear MCP audit history or reset all MCP client registrations in **Settings > MCP**.
- Uninstall JTS Terminal to remove its sandboxed local container data (and remove any previously exported files or Keychain items you no longer need).

---

## 8. Contact and Support

For privacy questions, bug reports, or support requests, please open an issue on GitHub:

- **Support & Issues:** [https://github.com/leixyou/JTS-Terminal-2.0/issues](https://github.com/leixyou/JTS-Terminal-2.0/issues)
- **Source & Releases:** [https://github.com/leixyou/JTS-Terminal-2.0](https://github.com/leixyou/JTS-Terminal-2.0)

If you submit an issue on GitHub, please do **not** include passwords, private keys, Bearer tokens, or sensitive server output. Information submitted on GitHub is governed by GitHub's privacy statement.
