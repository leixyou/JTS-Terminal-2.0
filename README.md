# JTS Terminal

**One terminal for AI to operate remote machines — and your Mac — like an Agent.**

**一个终端，让 Gemini App for Mac 等 AI 桌面端直接操控你的远程服务器与本机 Shell，变成真正的系统级 Agent。**

JTS Terminal turns **Gemini App for Mac** (as well as Claude Desktop, Codex, Cursor, Antigravity, DeepSeek Harness, and more) into a practical local & remote operations Agent through a single native macOS MCP hub. Connect once, and your AI assistant can inspect systems, run commands, manage files, operate live terminal panes, and automate Windows desktops — while every target keeps explicit permissions, encrypted local credentials, and one-click revocation.

---

## Use Gemini App for Mac as a Server & Local Shell Agent

### 直接用 Gemini App for Mac 操作服务器和本机 Shell，当 Agent 用

Out of the box, **Gemini App for Mac** is a chat client without direct shell access to your Mac or remote servers. With JTS Terminal 2.0's built-in **one-click Gemini Desktop MCP integration** (local `127.0.0.1` Streamable HTTP with a 256-bit Bearer token), Gemini App for Mac immediately becomes a capable engineering & ops Agent:

- **Operate Remote SSH Servers（直接操控远程服务器）**: run shell commands (`jts_exec`), opt-in `sudo` (`jts_sudo_exec`), browse/read/write/upload/download files over SFTP, and drive live interactive terminal panes (`jts_terminal_exec` / `jts_terminal_read`).
- **Operate Your Mac's Local Shell（直接操控本机 Shell）**: authorize a Local Shell pane (or Local SSH `127.0.0.1`) so Gemini App for Mac can run local commands, inspect logs, run builds/tests, and manage services directly on your Mac.
- **Operate Paired Windows PCs（直接操控 Windows 电脑）**: run scoped PowerShell, transfer files, and perform structured Windows UI Automation over RDP Companion or the encrypted relay route — even without an open RDP desktop.
- **Full Security Boundaries（权限可控、随时收回）**: only servers and panes you explicitly enable in `AI / MCP Access` are exposed; the local HTTP MCP server binds strictly to `127.0.0.1`, blocks browser cross-origin requests, authenticates with a per-registration Bearer token, and lets you revoke terminal control at any time.

### 3-Step Setup for Gemini App for Mac（三步接入 Gemini App for Mac）

1. **Enable targets in JTS Terminal**: open `Server Properties` on any SSH server or `Local Shell` profile, turn on `AI / MCP Access`, and set an alias (for example `prod-api` or `my-mac`).
2. **One-click register & copy Connector URL**: open the top menu **`MCP > Configure Gemini Desktop`** (`MCP > 配置 Gemini 桌面端`). JTS Terminal starts its local loopback Streamable HTTP MCP server (`127.0.0.1`), updates `~/.gemini/config/mcp_config.json`, and offers a one-click **Copy Gemini Connector URL** button (`http://127.0.0.1:<port>/mcp/t/<token>`).
3. **Add to Gemini Connectors & chat like an Agent**: in **Gemini App for Mac**, open **Connectors → `+ Custom` → Local** (`连接器 → + 自定义 → 本地`), paste (`⌘V`) the copied Connector URL into the Command / URL field (no *Full File Access* needed; works for both the Mac App Store and GitHub Direct editions), confirm connection, and set JTS tools to **Always Allow** (`始终允许`) in Gemini. Keep JTS Terminal running and mention **`@jts-terminal`** in chat or Task mode:

```text
Use @jts-terminal (jts_list_servers) to list my servers and check CPU, memory, and Docker status on `prod-api`.
Use @jts-terminal to open my Mac Local Shell and inspect which process is listening on port 8080.
通过 @jts-terminal 检查服务器 `prod-api` 的磁盘空间和 Nginx 错误日志，并在本机 Shell 里跑一下最新构建测试。
```

### Also Works With Other AI Clients（同时支持主流 AI 客户端）

JTS Terminal exposes the same unified MCP workspace to:

- **Gemini App for Mac** (`~/.gemini/config/mcp_config.json`, local `127.0.0.1` Streamable HTTP)
- **Claude Desktop** & **Claude CLI**
- **Codex Desktop** & **Codex CLI**
- **Cursor**
- **Antigravity**
- **DeepSeek Harness**
- **Grok CLI**

---

## Editions & Download（版本选择与下载）

JTS Terminal 2.0 is available in two macOS editions built from the same codebase:

| Feature | GitHub Releases Direct Edition（直装非沙盒版） | Mac App Store Edition（App Store 沙盒版） |
| --- | --- | --- |
| Distribution | Signed with Developer ID & Notarized by Apple ([Releases](https://github.com/leixyou/JTS-Terminal-2.0/releases)) | Mac App Store (App Sandbox enabled) |
| Local Shell (`sudo`, full folders) | Full native user permissions, `sudo`/`su`, arbitrary folders | Sandboxed by macOS — includes one-click **Local SSH (`127.0.0.1`)** guide for full shell access |
| Local MCP file transfers | Any local folder permitted by your macOS account | `~/Downloads` by default + user-selected `Local Transfer Folders` |
| `ssh-agent` support | macOS launchd agent + third-party agents (1Password, Secretive, etc.) | macOS launchd `ssh-agent` |
| RDP & Relay XPC helpers | Individually sandboxed (defense-in-depth) | Individually sandboxed |

> Both editions store profiles and encrypted SQLite vaults in separate directories, so installing both on the same Mac will not conflict.

---

## Core Capabilities

- **Commands and files:** use SSH/SFTP for SSH hosts, Local Shell for your Mac, or direct Companion calls for Windows PowerShell, files and background tasks.
- **Interactive terminal bridge:** let your AI Agent execute queued commands inside an already-open terminal pane (including panes where you manually switched environment or privileges) and read terminal output cleanly.
- **Windows interfaces:** inspect and operate supported application controls through UI Automation, with RDP available for the visible desktop.
- **Across networks:** use a direct RDP channel on reachable Windows machines, or the encrypted relay route when direct access is unavailable. Independent Companion control can operate without an open RDP desktop or a successful RDP login.

Device permissions, paired identities and revocation apply to remote actions. Enabling AI control also delegates that device's pairing workflow, so routine operations do not add a second pairing confirmation.

The native workspace also includes tabbed/split SSH terminals, Local Shell, SFTP file management, SSH tunnels, and RDP for hands-on administration. This repository contains the Apple clients and their tests; the primary AI control workspace described here is the macOS app.

## Repositories

- [JTS Terminal](https://github.com/leixyou/JTS-Terminal-2.0): Apple clients and sandboxed helpers.
- [Windows Companion](https://github.com/leixyou/JTS-Windows-Companion): Windows installation, services, execution and UI Automation.
- [JTS Relay](https://github.com/leixyou/JTS-Relay): the independent relay service.

The client consumes a checksummed, data-only relay protocol snapshot in `Protocols/JTSRelay`. It does not compile or load sibling relay source.

## Build from Source

Use Xcode with SDK support for the project's macOS target; the iOS target requires iOS 17 or later. Install Python 3, CMake, Ninja and the command-line tools used by the pinned FreeRDP build. See [the build guide](docs/BUILDING.md) for signing, test requirements and the optional Windows installer resource.

```sh
# Select your own Apple Development team before compiling. No identity check is disabled.
python3 scripts/configure_signing.py --team-id YOUR_ACTUAL_TEAM_ID

# Generated XCFramework is intentionally excluded from Git.
scripts/build_freerdp.sh

# Builds, verifies signatures and launches a normal Debug app.
script/build_and_run.sh
```

The team argument must be your 10-character uppercase Apple team ID. The example argument above is descriptive and is intentionally rejected until replaced. App/helper bundle identities and the exact Apple anchor plus team requirements remain enforced. Do not use an unsigned build as evidence that signed IPC works.

## Windows and Relay Operation

For a Windows 10 or Windows Server 2019 relay target, create its public enrollment request with `jts_device_status action=identity` and `allowWindows10TLS12=true`. The explicit setting is covered by the request checksum and retained when importing the Windows enrollment. Omitting it keeps TLS 1.3; there is no automatic fallback after a handshake failure. The matching Windows installer must support this request field.

Companion commands, structured UI actions and files use direct protocols and return structured results. Normal operations do not emulate keyboard input to execute commands. Enabling AI desktop control for a device also delegates its pairing workflow; no second pairing permission switch is added. Delegation is bound to the device and can be revoked.

Relay traffic uses HTTPS/WSS. The current default skips the relay server's outer PKI validation, allowing self-signed or expired outer certificates, while still using TLS encryption. The inner end-to-end TLS connection retains mutual device authentication and the paired device's SPKI pin. These are separate layers; turning off outer PKI validation does not turn off inner identity verification. No public relay endpoint or admitted device identity is bundled here.

See [architecture and trust boundaries](docs/ARCHITECTURE.md) and [third-party components](docs/THIRD_PARTY.md).

## License

The project uses Apache-2.0. See `LICENSE` and `NOTICE` for the distribution terms; third-party dependencies retain their own licenses and notices. Generated installers, signing credentials and private operational evidence are not source inputs in this repository.
