# 🤖 Sloppy - AI Agents that increase your vibe

<p align="center">
  <picture>
    <img src="Assets/sloppy_github_banner.png" alt="Sloppy Banner" width="500"/>
  </picture>
</p>

> Did you catch your Sloppie?

[![Ask DeepWiki](https://deepwiki.com/badge.svg)](https://deepwiki.com/TeamSloppy/Sloppy)
[![License](https://img.shields.io/badge/license-AGPL--3.0-blue.svg)](https://github.com/TeamSloppy/Sloppy/blob/main/LICENSE)
[![](https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2FTeamSloppy%2FSloppy%2Fbadge%3Ftype%3Dswift-versions)](https://swiftpackageindex.com/TeamSloppy/Sloppy)
[![](https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2FTeamSloppy%2FSloppy%2Fbadge%3Ftype%3Dplatforms)](https://swiftpackageindex.com/TeamSloppy/Sloppy)

Sloppy is a multi-agent runtime for building operator-visible AI workflows in Swift 6 on macOS, Linux, and Windows. It combines a rule-based orchestration core, branch and worker execution, persistent runtime state, model/provider plugins, channel integrations, a terminal UI, and a React dashboard for observing what the system is doing.

Sloppy Community is free for companies of every size. Teams that need SSO,
fine-grained policy, audit export, or a commercial alternative to the AGPL can
[contact sales](https://sloppy.team/) about Sloppy Enterprise.

## Sloppy Live for Mac

The show just moved to 8 PM. Say **“Change the poster to 8 PM.”** Then, **“The ticket too.”** Live keeps the conversation going as you move between windows.

<p align="center">
  <img src="Assets/gallery/sloppy-live.gif" width="840" alt="Animated example of Sloppy Live changing the time from 7 PM to 8 PM on an Orbit poster and ticket" />
</p>

[Download for macOS 26+](https://github.com/TeamSloppy/Sloppy/releases/download/v2.7.0/Sloppy-macos-universal-2.7.0.dmg) · [Set up Live](ClientNative/docs/desktop-companion.md#sloppy-live)

Sign in once and keep your local Core running. Open **Sloppy Live** from Applications, choose a model and click **Start listening**. With Desktop Companion running, press <kbd>Control</kbd> + <kbd>Shift</kbd> + <kbd>L</kbd> to open or close Live.

<table>
  <tr>
    <td width="50%" valign="top">
      <strong>Choose a model just for Live</strong>
      <p>Your other chats keep their settings.</p>
      <img src="Assets/gallery/sloppy-live-model.png" alt="Live model picker with GPT-6.1 Terra selected and reasoning set to Low" />
    </td>
    <td width="50%" valign="top">
      <strong>Run voice recognition on your Mac</strong>
      <p>Install Whisper for speech and Qwen3 for quick app launches.</p>
      <img src="Assets/gallery/sloppy-live-setup.png" alt="Optional 2.41 GB download for local speech recognition and app launches" />
    </td>
  </tr>
</table>

## 🖼️ Gallery

See Sloppy as operators experience it: a shared control plane for chatting with agents, tracking projects and tasks, and steering work from desktop or mobile.

<table>
  <tr>
    <td width="50%">
      <img src="Assets/gallery/sloppy-dashboard-overview.png" alt="Sloppy dashboard overview" />
      <br />
      <sub><strong>Runtime overview</strong> — channels, activity, and operator-visible state in one place.</sub>
    </td>
    <td width="50%">
      <img src="Assets/gallery/sloppy-dashboard-chat.png" alt="Sloppy dashboard chat with an agent" />
      <br />
      <sub><strong>Agent chat</strong> — project-aware conversations with tool-driven execution.</sub>
    </td>
  </tr>
  <tr>
    <td width="50%">
      <img src="Assets/gallery/sloppy-dashboard-projects.png" alt="Sloppy dashboard project workspace" />
      <br />
      <sub><strong>Project workspace</strong> — organize channels, actors, and work context.</sub>
    </td>
    <td width="50%">
      <img src="Assets/gallery/sloppy-dashboard-tasks.png" alt="Sloppy dashboard task board" />
      <br />
      <sub><strong>Task board</strong> — plan, execute, and audit autonomous work.</sub>
    </td>
  </tr>
</table>

<p align="center">
  <img src="Assets/gallery/sloppy-mobile-client.png" alt="Sloppy mobile client" width="360" />
  <br />
  <sub><strong>Mobile control</strong> — keep your agents reachable from your phone.</sub>
</p>

## 🎯 Sloppy is right for you if

✅ You vibe-code and want AI agents that handle the boring stuff while you focus on ideas

✅ You want personal master agents — like a team of experts that execute anything you ask

✅ You automate repetitive workflows and need agents that run reliably, not just once

✅ You orchestrate multiple AI agents (Claude, Codex, Cursor, OpenClaw) and need one place to see what everyone is doing

✅ You want agents running autonomously 24/7, but still want to audit, steer, and chime in when needed

✅ You want native macOS & iOS apps, a web dashboard, plus Telegram & Discord — all talking to the same runtime

✅ You want to manage your autonomous workflows from your phone

## 💡 What Is Sloppy

Sloppy is a control plane for AI agents and tool-driven workflows.

At its core, the project provides:

| Component | Purpose |
| --- | --- |
| `sloppy` | 🖥️ HTTP API, routing layer, orchestration services, persistence, scheduling, and plugin bootstrap |
| `AgentRuntime` | 🧠 Runtime model built around `Channel`, `Branch`, `Worker`, `Compactor`, and `Visor` |
| `PluginSDK` | 🔌 Extension points for model providers, tools, memory, and gateways |
| `Node` | ⚙️ Standalone `sloppy-node` process wrapper for local computer control |
| `Dashboard` | 📊 Vite/React UI for runtime visibility |

The runtime is designed to keep agent execution structured, inspectable, and recoverable instead of collapsing everything into one opaque prompt loop.

## ✨ Features

| Feature | What it provides |
| --- | --- |
| 🔀 Channel / Branch / Worker runtime | Separates user interaction, focused work, and execution flows |
| 📐 Rule-based routing | Makes route decisions deterministic and inspectable |
| 🏗️ Worker modes | Supports both interactive and fire-and-forget workers |
| 📦 Compaction | Triggers summarization on context thresholds |
| 👁️ Visor bulletins | Produces periodic memory digests for operators |
| 💾 SQLite persistence | Stores channels, tasks, events, artifacts, and bulletins |
| 🔌 Plugin system | Extends models, tools, memory, and gateways without hard-coding providers |
| 🤖 `AnyLanguageModel` bridge | Connects providers such as OpenAI and Ollama |
| 💬 Telegram gateway | Bridges Telegram chats into Sloppy channels |
| 🖥️ Terminal UI | Opens project-aware chat, model/provider pickers, slash commands, and file context from `sloppy` |
| 📊 Dashboard | Exposes chat, activity, artifacts, and runtime state in the UI |

## 🧩 Problems Sloppy Solves

Sloppy is built for teams that need more structure than a single-agent chatbot can provide.

| Problem | How Sloppy addresses it |
| --- | --- |
| 🔍 Agent behavior is too opaque | Turns execution into explicit runtime entities and lifecycle events |
| ⏳ Long-running flows are hard to understand | Persists state, artifacts, and event logs |
| 📈 Context grows too quickly | Splits work into branches and workers and returns concise outputs |
| 💰 Token costs drift upward | Uses compaction and short structured payloads |
| 🧶 Integrations become fragmented | Unifies channels, tools, memory, and model providers behind one runtime |
| 🙈 Operators lack visibility | Exposes the system through an API and dashboard instead of raw prompt debugging |

## 🏆 Why We Are Different

What makes Sloppy distinct in its current form:

- 🦅 **Swift-first runtime** — the orchestration layer, persistence, HTTP transport, and executables live in a single Swift package.
- 🎯 **Deterministic routing before autonomy** — routing is policy-driven and inspectable, not hidden inside a monolithic LLM prompt.
- 👁️ **Runtime visibility as a product feature** — channels, workers, events, artifacts, and bulletins are first-class concepts.
- 🔌 **Plugin boundaries instead of hard-coded providers** — models, gateways, tools, and memory can evolve independently.
- 🏠 **Local-first development path** — you can run the core, SQLite persistence, dashboard, and local model integrations without building a large distributed system first.

## 🚀 Quick Start

**macOS (Apple silicon) and Linux (x86_64)** — install the ready-to-run CLI and web Dashboard:

```bash
curl -fsSL https://sloppy.team/install.sh | bash
```

No Swift, Node.js, Git, or Homebrew is needed. The installer verifies SHA-256 before
installing and adds `~/.local/bin` to your shell profile when needed. Open a new terminal:

```bash
sloppy       # terminal UI
sloppy run   # server + Dashboard at http://localhost:25102
```

**Windows** — paste this into PowerShell:

```powershell
irm https://sloppy.team/install.ps1 | iex
```

The Windows installer downloads a prebuilt archive, verifies SHA-256, and installs
Sloppy, the web Dashboard, Swift runtime DLLs, and the app-local Visual C++ runtime.
No Swift, Git, Node.js, Visual Studio Build Tools, Windows SDK, or administrator access
is required. Open a new terminal and run `sloppy` or `sloppy run`.

Windows requires a release containing `Sloppy-windows-x86_64.zip`; older releases,
including v2.5.0, only contain SloppyNode for Windows. The installer stops without
installing development tools if that full package is absent. Source installation is
an explicit developer option (`-FromSource`); see the [Windows guide](docs/guides/build-from-terminal.md#windows-powershell).

**Prefer an app?** [Download for macOS](https://github.com/TeamSloppy/Sloppy/releases/download/v2.5.1/Sloppy-macos-universal-2.5.0.dmg)
(macOS 26+, Apple silicon and Intel) · [iOS App Store](https://apps.apple.com/app/id6811777701).
The iOS link uses the assigned App Store ID; availability depends on App Store publication.

To build from a checkout instead, explicitly choose the source installer:

```bash
git clone https://github.com/TeamSloppy/Sloppy.git
cd Sloppy
bash scripts/install.sh --bundle       # CLI + Dashboard
bash scripts/install.sh --server-only  # CLI only
```

For a standalone local computer-control executor, install `sloppy-node` separately:

```bash
bash scripts/install-sloppy-node.sh
```

📖 For detailed install options, Docker, and configuration, see [docs/install.md](docs/install.md) and [docs/index.md](docs/index.md).

## ❓ FAQ

### Do I need an API key to run Sloppy?

No. The runtime, tests, and dashboard can run without OpenAI credentials. You only need provider-specific credentials when you want to use those providers.

### Which channels are supported?

The repository currently ships built-in Telegram and Discord channel plugins. The HTTP API is also a first-class entry point, and additional gateways can be added through the plugin system.

### Does Sloppy support MCP and ACP?

Yes. Sloppy can connect to external MCP servers and expose their tools/resources to agents, and it can delegate agent execution to external ACP-compatible coding agents.

### Where does Sloppy store data?

The default runtime uses SQLite for persistence. Workspace data, logs, artifacts, and related runtime files are created under the configured workspace root.

### Does Sloppy have observability tooling built in?

Yes. The dashboard, persisted events, artifact tracking, and Visor bulletins are all part of the current product surface, not future roadmap items.

### Is there a native app?

Yes. The repository includes an Apple client workspace in `Apps/Client`. It is currently an internal-first native client, built separately from the root server package.

### Does Sloppy support Linux?

Yes. Linux is part of the active build and release matrix in CI. For direct terminal builds on Ubuntu or Debian-based systems, install `libsqlite3-dev` before running Swift commands.

### Where can I read more about the architecture?

Learn more about Sloppy in [DeepWiki](https://deepwiki.com/TeamSloppy/Sloppy)

## 🤝 Contributing

Contributions should stay aligned with the current architecture, validation steps, and repository rules. External contributors must accept the project [CLA](CLA.md) before a contribution is merged.

📖 Start here: [contributing guide](CONTRIBUTING.md), [install](https://docs.sloppy.team/install), and [development workflow](https://docs.sloppy.team/guides/development-workflow).

## ⭐ Star History

[![Star History Chart](https://api.star-history.com/svg?repos=TeamSloppy/Sloppy&type=Date)](https://www.star-history.com/?repos=teamsloppy%2Fsloppy&type=date&legend=top-left)

## 📄 License

Sloppy v2 server, runtime, Dashboard, and SloppyNode are released under
`AGPL-3.0-only`. Public protocols, SDKs, plugin examples, and native clients
remain MIT licensed. See the [license map](LICENSES/README.md) and
[Corresponding Source offer](SOURCE_OFFER.md).

`v1.3.1` and earlier copies permanently retain the MIT rights that accompanied
them. Sloppy Enterprise customers can obtain commercial rights to core under a
signed Sloppy License and Order Form.
