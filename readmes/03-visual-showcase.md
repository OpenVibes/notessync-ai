<div align="center">

# NotesSync AI

**Self-hosted, offline-first Notion-style notes — synced across macOS & Android, searchable via hybrid RAG, and editable by AI over MCP.**

Write on your Mac or Android device with zero cloud lock-in, keep everything indexed locally with Ollama, and let Claude Code or Claude Desktop read and edit notes through `/mcp`.

[![Release v0.1.0](https://img.shields.io/badge/release-v0.1.0-0969da?style=flat-square)](https://github.com/OpenVibes/notessync-ai/releases/tag/v0.1.0)
[![License: MIT](https://img.shields.io/badge/license-MIT-2da44e?style=flat-square)](LICENSE)
[![macOS 14+ Apple Silicon](https://img.shields.io/badge/macOS-14%2B%20Apple%20Silicon-000000?style=flat-square&logo=apple&logoColor=white)](#platform-setup)
[![Android 10+](https://img.shields.io/badge/Android-10%2B-3DDC84?style=flat-square&logo=android&logoColor=white)](#platform-setup)
[![FastAPI + PostgreSQL 17 + pgvector](https://img.shields.io/badge/server-FastAPI%20%2B%20pgvector-009688?style=flat-square&logo=fastapi&logoColor=white)](#architecture)
[![Ollama + MCP /mcp](https://img.shields.io/badge/AI-Ollama%20%2B%20MCP-8250df?style=flat-square)](#connect-your-ai-via-mcp)

<p>
  <a href="#inside-the-app">Screenshots</a> &nbsp;·&nbsp;
  <a href="#features">Features</a> &nbsp;·&nbsp;
  <a href="#architecture">Architecture</a> &nbsp;·&nbsp;
  <a href="#platform-setup">Platform Setup</a> &nbsp;·&nbsp;
  <a href="#connect-your-ai-via-mcp">MCP &amp; 14 AI Tools</a> &nbsp;·&nbsp;
  <a href="https://github.com/OpenVibes/notessync-ai/releases/tag/v0.1.0">Download v0.1.0</a>
</p>

</div>

---

## Inside the App

<table>
  <tr>
    <td width="50%" align="center" valign="top">
      <a href="docs/images/mac-page.png">
        <img src="docs/images/mac-page.png" alt="NotesSync AI macOS block editor with nested sidebar page tree, conflict badge, and sync status" width="100%" />
      </a>
      <br />
      <strong>Block Editor, Page Tree &amp; Conflict Badges</strong>
      <br />
      <sub>Nested pages, favorites, live inline Markdown styling, <code>/</code> slash commands, callouts, conflict copy pills, and real-time sync status.</sub>
    </td>
    <td width="50%" align="center" valign="top">
      <a href="docs/images/mac-ai.png">
        <img src="docs/images/mac-ai.png" alt="NotesSync AI Ask AI side panel with cited sources and offline connection notice" width="100%" />
      </a>
      <br />
      <strong>Ask AI with Numbered Citations</strong>
      <br />
      <sub>Query <em>This page</em> or <em>All notes</em> via Ollama (<code>qwen2.5:7b</code>) with clickable <code>[1]</code> sources, related pages, one-click insert, and clear offline states.</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center" valign="top">
      <a href="docs/images/mac-switcher.png">
        <img src="docs/images/mac-switcher.png" alt="NotesSync AI Cmd+K quick switcher showing recent pages and parent breadcrumbs" width="100%" />
      </a>
      <br />
      <strong>Instant ⌘K Quick Switcher</strong>
      <br />
      <sub>Jump between nested pages with keyboard navigation—backed by server hybrid keyword + semantic search online and local FTS offline.</sub>
    </td>
    <td width="50%" align="center" valign="top">
      <a href="docs/images/mac-trash.png">
        <img src="docs/images/mac-trash.png" alt="NotesSync AI Trash view showing Restore, Delete forever, and Empty Trash controls" width="100%" />
      </a>
      <br />
      <strong>Safe Trash &amp; Subtree Restore</strong>
      <br />
      <sub>Deleted pages stay recoverable with their sub-pages intact until you explicitly choose <em>Delete forever</em> or <em>Empty Trash</em>.</sub>
    </td>
  </tr>
</table>

<p align="center">
  <sub>Captured on the native macOS app. The Android app implements the same workflows in Jetpack Compose against <a href="docs/CONTRACT.md"><code>docs/CONTRACT.md</code></a>.</sub>
</p>

---

## Features

<table>
  <tr>
    <td width="33%" valign="top">
      <h3>🧱 Block Markdown Editor</h3>
      Write in nested pages with emoji icons, favorites, and a unified Markdown subset: <code># </code> headings, nested bullets, numbered lists, <code>- [ ]</code> to-dos, quotes, GitHub <code>[!NOTE]</code>–<code>[!CAUTION]</code> callouts, fenced code, dividers, images, GFM tables, and <code>page://</code> links. Markdown shortcuts and a <code>/</code> menu work alongside byte-for-byte round-trip serialization.
    </td>
    <td width="33%" valign="top">
      <h3>🔄 Offline-First Three-Way Sync</h3>
      Every edit saves immediately to local SQLite (macOS) or Room (Android) and syncs push-then-pull using revisions and monotonic <code>seq</code> cursors. Concurrent edits from multiple devices merge line-by-line on the server; overlapping lines keep both versions by creating a <code>(conflict copy)</code> page beside the original.
    </td>
    <td width="33%" valign="top">
      <h3>🔍 Hybrid + Semantic Search</h3>
      Changes re-index automatically in the background (~2 s debounce) using Markdown-aware chunking (~1200 chars, never splitting code fences). Online search merges PostgreSQL <code>tsvector</code> + <code>pg_trgm</code> with 1024-dim <code>bge-m3</code> pgvector embeddings via Reciprocal Rank Fusion (<code>k = 60</code>); offline search falls back to SQLite FTS5 or Room FTS4.
    </td>
  </tr>
  <tr>
    <td width="33%" valign="top">
      <h3>✨ Local RAG &amp; AI Rewrites</h3>
      Powered locally by Ollama (<code>qwen2.5:7b</code> default). Ask questions scoped to one page subtree or across all notes with numbered <code>[1]</code> citations and related pages, or run 10 inline AI actions (<code>summarize</code>, <code>improve</code>, <code>fix_grammar</code>, <code>shorter</code>, <code>longer</code>, <code>continue</code>, <code>action_items</code>, <code>explain</code>, <code>translate</code>, <code>custom</code>).
    </td>
    <td width="33%" valign="top">
      <h3>🤖 Built-in MCP Server (<code>/mcp</code>)</h3>
      Connect Claude Code, Claude Desktop, or any Streamable HTTP MCP client using revocable <code>nsk_</code> personal API tokens. All 14 tools share the server's page service—every AI edit records a <code>page_revisions</code> entry (<code>source = "mcp"</code>), bumps <code>seq</code>, triggers re-indexing, and syncs to every device.
    </td>
    <td width="33%" valign="top">
      <h3>🔐 Private &amp; Self-Hosted</h3>
      Run FastAPI + PostgreSQL 17 (<code>pgvector</code>) on your own machine inside a private network such as Tailscale. Accounts use Argon2id passwords, rotating 90-day refresh tokens, 1-hour access JWTs, automatic registration locking after the first account (<code>ALLOW_REGISTRATION=false</code>), macOS Keychain storage, and AES-256-GCM Android Keystore encryption.
    </td>
  </tr>
</table>

---

## Architecture

```mermaid
flowchart LR
    mac["macOS App (SwiftUI + SQLite FTS5)"]
    and["Android App (Compose + Room FTS4)"]
    mcp["MCP Clients (Claude Code / Desktop)"]
    srv["FastAPI Server (:8800)"]
    db["PostgreSQL 17 + pgvector"]
    ol["Ollama (bge-m3 + qwen2.5:7b)"]

    mac <-->|"REST & Sync /api/v1"| srv
    and <-->|"REST & Sync /api/v1"| srv
    mcp <-->|"Streamable HTTP /mcp"| srv
    srv <-->|"SQLAlchemy + asyncpg"| db
    srv <-->|"Embeddings & LLM"| ol
```

| Component | Directory | Tech Stack | Guide |
|---|---|---|---|
| **Sync & AI Server** | [`server/`](server/) | Python 3.13, FastAPI, SQLAlchemy 2, Alembic, PostgreSQL 17 (`pgvector`, `pg_trgm`, `unaccent`), `merge3`, Ollama | [`server/README.md`](server/README.md) |
| **macOS App** | [`apps/macos/`](apps/macos/) | Swift 6, SwiftUI + AppKit (`NSTextView` per block), zero third-party deps, SQLite + FTS5, Keychain (macOS 14+, Apple Silicon) | [`apps/macos/README.md`](apps/macos/README.md) |
| **Android App** | [`apps/android/`](apps/android/) | Kotlin, Jetpack Compose (Material 3), `:markdown` module, Room + FTS4, WorkManager, `AndroidKeyStore` AES-256-GCM (Android 10+) | [`apps/android/`](apps/android/) |
| **Contract & MCP** | [`docs/`](docs/) | Single shared API, sync & Markdown spec + built-in `/mcp` Streamable HTTP server | [`docs/CONTRACT.md`](docs/CONTRACT.md) · [`docs/MCP.md`](docs/MCP.md) |

---

## Platform Setup

> **Prebuilt Release (`v0.1.0`)**: Download `NotesSync-AI-0.1.0.dmg` (macOS 14+ Apple Silicon) and `NotesSync-AI-0.1.0.apk` (Android 10+) from the [v0.1.0 Release](https://github.com/OpenVibes/notessync-ai/releases/tag/v0.1.0). Because the apps talk plain HTTP, run your server on a private network such as [Tailscale](https://tailscale.com) rather than exposing port `8800` publicly.

<details>
<summary><strong>🐳 Server Setup — Docker Compose + Ollama (<code>server/</code>)</strong></summary>

**Requirements:** Docker with Compose, plus [Ollama](https://ollama.com) running on the same machine.

1. **Pull the embedding and LLM models:**

   ```bash
   ollama pull bge-m3
   ollama pull qwen2.5:7b
   ```

2. **Configure secrets and start PostgreSQL + the API server:**

   Before running Compose, edit `server/.env` to set `POSTGRES_PASSWORD` and `JWT_SECRET` (generate one with `openssl rand -hex 32`).

   ```bash
   cd server && cp .env.example .env && docker compose up -d --build
   ```

3. **Verify the server is healthy:**

   ```bash
   curl http://localhost:8800/api/v1/health
   ```

   Expected output: `{"status":"ok","version":"0.1.0","db":true,"ollama":true}`.

4. **Admin CLI & tests** (run inside `server/`):

   - Registration is open only until the first account exists (unless `ALLOW_REGISTRATION=true`), or create accounts via CLI:

     ```bash
     docker compose exec api python -m app.cli create-user <username>
     ```

   - Issue a personal API token (`nsk_...`) or enqueue re-indexing:

     ```bash
     docker compose exec api python -m app.cli create-token <username> "Claude Code"
     docker compose exec api python -m app.cli reindex [--all]
     ```

   - Run the backend pytest suite (against `notessync_test` on the Compose `db` service):

     ```bash
     docker compose exec api python -m pytest
     ```

   See [`server/README.md`](server/README.md) for all environment variables and `pg_dump` / `pg_restore` backup commands.

</details>

<details>
<summary><strong>🍎 macOS App Setup — DMG Install or Source Build (<code>apps/macos/</code>)</strong></summary>

**Requirements:** macOS 14+ on Apple Silicon (for building from source: Swift 6 toolchain via Xcode or Command Line Tools; Pillow only if regenerating `AppIcon.icns`).

1. **Install from Release (`v0.1.0`):**
   - Download `NotesSync-AI-0.1.0.dmg` from [Release v0.1.0](https://github.com/OpenVibes/notessync-ai/releases/tag/v0.1.0) and drag **NotesSync AI** to Applications.
   - The app is ad-hoc signed and not notarized. On first launch, right-click the app and choose **Open** (or clear quarantine with `xattr -dr com.apple.quarantine "/Applications/NotesSync AI.app"`).
   - Enter your server URL (for example `http://my-server:8800`), then create an account or log in.

2. **Test and build from source:**

   ```bash
   cd apps/macos && swift test
   ```

   ```bash
   apps/macos/build.sh
   ```

   `apps/macos/build.sh` builds the release binary, assembles `apps/macos/dist/NotesSync AI.app`, ad-hoc signs it, and packages `apps/macos/dist/NotesSync-AI-0.1.0.dmg`.

   See [`apps/macos/README.md`](apps/macos/README.md) for keyboard shortcuts, live-server test flags, and local SQLite paths.

</details>

<details>
<summary><strong>🤖 Android App Setup — APK Install or Source Build (<code>apps/android/</code>)</strong></summary>

**Requirements:** Android 10+ (API 29+) to install (for building from source: JDK 21 and Android SDK platform 35 with build-tools 36).

1. **Install from Release (`v0.1.0`):**
   - Download `NotesSync-AI-0.1.0.apk` from [Release v0.1.0](https://github.com/OpenVibes/notessync-ai/releases/tag/v0.1.0), open it on your device, and allow installing from that source.
   - Enter your server URL (for example `http://my-server:8800`), then create an account or log in.

2. **Test and build from source:**

   ```bash
   apps/android/build.sh test
   apps/android/build.sh debug
   apps/android/build.sh release
   ```

   - `test` runs unit tests across `:markdown` and `:app`.
   - `debug` outputs `apps/android/app/build/outputs/apk/debug/app-debug.apk`.
   - `release` outputs `apps/android/dist/NotesSync-AI-0.1.0.apk` and signs it if `apps/android/keystore/keystore.properties` exists (create a release key once with `apps/android/make-key.sh`).

   Notes live locally in Room (`notessync.db`) with FTS4 search, WorkManager runs periodic sync every 15 minutes (plus expedited sync after offline edits), and session tokens are encrypted with `AndroidKeyStore` (AES-256-GCM).

</details>

---

## Connect Your AI via MCP

Open **Settings → AI access** in the macOS or Android app to create a revocable `nsk_...` personal API token. On macOS, you can click **Connect Claude Code on this Mac** right after creating a token, or run:

```bash
claude mcp add --transport http notessync http://my-server:8800/mcp --header "Authorization: Bearer nsk_..."
```

<details>
<summary><strong>Claude Desktop setup (<code>claude_desktop_config.json</code> via <code>mcp-remote</code>)</strong></summary>

Add the following entry to `claude_desktop_config.json` (`~/Library/Application Support/Claude/claude_desktop_config.json` on macOS, `~/.config/Claude/claude_desktop_config.json` on Linux, `%APPDATA%\Claude\claude_desktop_config.json` on Windows) and restart Claude Desktop:

```json
{
  "mcpServers": {
    "notessync": {
      "command": "npx",
      "args": [
        "-y",
        "mcp-remote",
        "http://my-server:8800/mcp",
        "--allow-http",
        "--header",
        "Authorization: Bearer nsk_..."
      ]
    }
  }
}
```

> `--allow-http` is required by `mcp-remote` for plain HTTP URLs inside a private network (such as Tailscale). See [`docs/MCP.md`](docs/MCP.md) for JSON tool call examples.

</details>

### Available MCP Tools (14)

| Tool | Inputs | Purpose |
|---|---|---|
| `list_pages` | `parent_id?`, `include_trash?` | List direct children (or top-level pages) with icon, child count, and `updated_at`. |
| `get_page_tree` | `root_id?`, `max_depth?` | Return an indented Markdown hierarchy outline with page UUIDs. |
| `search_notes` | `query`, `mode?`, `limit?` | Search notes (`hybrid`, `keyword`, or `semantic`) with heading paths and snippets. |
| `read_page` | `page_id`, `with_line_numbers?` | Read metadata (`rev`, `parent_id`, `updated_at`), child list, and full Markdown content. |
| `create_page` | `title`, `content?`, `parent_id?`, `icon?` | Create a new page and return its `id` and `rev`. |
| `update_page` | `page_id`, `title?`, `content?`, `icon?`, `is_favorite?`, `expected_rev?` | Replace specified page fields with optional optimistic `expected_rev` lock. |
| `edit_page` | `page_id`, `edits`, `expected_rev?` | Atomically apply ordered `{old_text, new_text}` edits where each `old_text` matches once. |
| `append_to_page` | `page_id`, `content`, `under_heading?` | Append Markdown to the end of a page or under a specific heading section. |
| `move_page` | `page_id`, `new_parent_id?`, `after_page_id?` | Reparent and/or reorder a page after a sibling (rejects cycles). |
| `delete_page` | `page_id`, `permanent?` | Move a page to Trash, or permanently purge it and its subtree (`permanent=true`). |
| `restore_page` | `page_id` | Restore a trashed page from Trash. |
| `list_recent` | `limit?` | List the most recently updated active pages. |
| `find_related` | `page_id`, `limit?` | Find semantically similar pages via pgvector embeddings. |
| `ask_notes` | `question`, `page_id?` | Return a server-side RAG answer grounded in your notes with `[n]` citations. |

---

<div align="center">
  <sub>
    <a href="docs/CONTRACT.md">Shared Contract</a> &nbsp;·&nbsp;
    <a href="docs/MCP.md">MCP Guide</a> &nbsp;·&nbsp;
    <a href="server/README.md">Server Docs</a> &nbsp;·&nbsp;
    <a href="apps/macos/README.md">macOS Docs</a> &nbsp;·&nbsp;
    <a href="LICENSE">MIT License</a>
  </sub>
</div>
