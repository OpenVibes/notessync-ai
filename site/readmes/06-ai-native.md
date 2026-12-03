<div align="center">
  <h1>NotesSync AI</h1>
  <p>
    <strong>Your notes, readable and editable by your AI.</strong><br />
    A self-hosted, offline-first Notion-style workspace with a built-in MCP server, local RAG, and native macOS &amp; Android apps.
  </p>
</div>

<p align="center">
  <a href="https://github.com/OpenVibes/notessync-ai/releases/tag/v0.1.0"><img src="https://img.shields.io/badge/release-v0.1.0-2563eb?style=flat-square" alt="Release v0.1.0" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-16a34a?style=flat-square" alt="MIT License" /></a>
  <img src="https://img.shields.io/badge/MCP-14_tools_at_%2Fmcp-7c3aed?style=flat-square" alt="MCP 14 tools at /mcp" />
  <img src="https://img.shields.io/badge/macOS-14%2B_(Apple_Silicon)-111827?style=flat-square" alt="macOS 14+ Apple Silicon" />
  <img src="https://img.shields.io/badge/Android-10%2B-0f766e?style=flat-square" alt="Android 10+" />
  <img src="https://img.shields.io/badge/stack-FastAPI_%C2%B7_pgvector_%C2%B7_Ollama-475569?style=flat-square" alt="FastAPI pgvector Ollama" />
</p>

Most note apps bolt on a read-only chatbot or trap your knowledge behind a cloud API. **NotesSync AI treats your AI as a first-class collaborator.**

Connect Claude Code, Claude Desktop, or any MCP client straight to your self-hosted sync server over Streamable HTTP (`/mcp`). Your AI can search your workspace semantically, read full pages with line numbers, make atomic surgical edits, organize your page tree, and synthesize new notes—and every edit shows up on your Mac and phone automatically, offline-safe and revision-tracked.

---

## What Your AI Can Do Through `/mcp`

Once connected, your AI works directly inside your notebook. Here is what happens when you give it real tasks:

### "Summarize this week's meeting notes into a page"

```text
You ──▶ "Summarize this week's meeting notes into a page under Projects."

Claude:
  1. list_recent(limit=10) or search_notes(query="meeting notes", mode="hybrid")
     ↳ Locates recent meeting pages and checks the Projects parent UUID via get_page_tree.
  2. read_page(page_id="...")
     ↳ Pulls the full Markdown content of each meeting note.
  3. create_page(
       title="Weekly Meeting Summary",
       parent_id="<projects-uuid>",
       icon="📝",
       content="## Decisions\n...\n\n## Action Items\n- [ ] ...\n\nSource: [Weekly sync](page://<id>)"
     )
     ↳ Writes canonical Markdown with clickable internal page links.
```

Result: A structured summary page appears in your **Projects** subtree across your macOS and Android apps on sync, complete with native checkboxes and `page://` links.

### "Add milk to my shopping list"

```text
You ──▶ "Add milk to my shopping list."

Claude:
  1. search_notes(query="shopping list")
     ↳ Finds the Shopping List page UUID and matching snippet.
  2. read_page(page_id="...")
     ↳ Checks existing headings and current list items so it doesn't duplicate anything.
  3. append_to_page(
       page_id="...",
       under_heading="Groceries",
       content="- [ ] Milk"
     )
     ↳ Appends cleanly under the Groceries section, joining the existing to-do list without breaking Markdown formatting.
```

### "Check off 'Finalize API docs'—without clobbering what I typed on my phone"

```text
You ──▶ "Mark 'Finalize API docs' done on the Q4 Release Checklist."

Claude:
  1. read_page(page_id="...", with_line_numbers=true)
     ↳ Reads current content and server revision (e.g. rev: 4).
  2. edit_page(
       page_id="...",
       expected_rev=4,
       edits=[{
         old_text: "- [ ] Finalize API docs",
         new_text: "- [x] Finalize API docs"
       }]
     )
     ↳ Atomic find-and-replace: each old_text must match exactly once, and expected_rev fails fast if a device pushed a newer revision first.
```

### "What tasks are still open, and what else relates to the roadmap?"

- **`ask_notes`** runs retrieval-augmented generation against your local Ollama LLM (`qwen2.5:7b`), scoped to all notes or a single `page_id` subtree, returning grounded answers with `[1]` `[2]` citations.
- **`find_related`** queries `pgvector` embeddings to surface semantically connected pages you may have forgotten to link.

> [!TIP]
> On initialization, the `/mcp` server hands clients explicit instructions covering NotesSync AI's Markdown subset (callouts, nested lists, fenced code blocks, `page://` links) and best practices (`search_notes` → `read_page` → `edit_page`).

---

## The 14 MCP Tools

Every endpoint at `/mcp` uses **Streamable HTTP** and authenticates via a revocable `nsk_…` personal API token (`Authorization: Bearer nsk_...`).

| Tool | Key Inputs | What It Does |
|---|---|---|
| `list_pages` | `parent_id?`, `include_trash?` | List direct children of a page (or top-level pages) with `id`, `icon`, `title`, child count, and `updated_at`. |
| `get_page_tree` | `root_id?`, `max_depth?` (`3`) | Return an indented Markdown hierarchy outline with page UUIDs. |
| `search_notes` | `query`, `mode?` (`"hybrid"`), `limit?` (`10`) | Run `hybrid` (keyword + semantic RRF), `keyword`, or `semantic` search; returns IDs, titles, heading paths, scores, and snippets. |
| `read_page` | `page_id`, `with_line_numbers?` (`false`) | Read page metadata (`rev`, `parent_id`, `updated_at`), child pages, and full Markdown content. |
| `create_page` | `title`, `content?`, `parent_id?`, `icon?` | Create a new page anywhere in the tree and return its `id`, `rev`, and `seq`. |
| `update_page` | `page_id`, `title?`, `content?`, `icon?`, `is_favorite?`, `expected_rev?` | Replace specified page fields; pass `expected_rev` to reject stale writes. |
| `edit_page` | `page_id`, `edits: [{old_text, new_text}]`, `expected_rev?` | Apply ordered exact find-and-replace edits atomically (each `old_text` must match once, or nothing changes). |
| `append_to_page` | `page_id`, `content`, `under_heading?` | Append Markdown to the end of a page or the end of a specific heading section. |
| `move_page` | `page_id`, `new_parent_id?`, `after_page_id?` | Reparent (or move to top level) and/or reorder after a sibling; rejects cycles. |
| `delete_page` | `page_id`, `permanent?` (`false`) | Move a page to Trash, or permanently purge the page and its subtree when `permanent=true`. |
| `restore_page` | `page_id` | Restore a trashed page from Trash. |
| `list_recent` | `limit?` (`10`) | List the most recently updated active pages. |
| `find_related` | `page_id`, `limit?` (`5`) | Find semantically similar pages using `pgvector` embeddings. |
| `ask_notes` | `question`, `page_id?` | Server-side RAG answer strictly grounded in your notes (or a `page_id` subtree) with `[n]` citations. |

See [`docs/MCP.md`](docs/MCP.md) for full JSON tool-call examples and client setup details.

---

## How AI Edits Sync to Every Device

AI agents do not bypass your sync engine—they plug into the exact same server-side page service (`source = "mcp"`) as your macOS and Android apps.

```mermaid
flowchart LR
    AI["Claude Code / Desktop<br/>(MCP over /mcp)"] -->|Bearer nsk_...| API["FastAPI Server<br/>+ Shared Page Service"]
    MAC["macOS App<br/>(SwiftUI · SQLite + FTS5)"] <-->|Push / Pull Sync<br/>/api/v1/sync/*| API
    AND["Android App<br/>(Compose · Room + FTS4)"] <-->|Push / Pull Sync<br/>/api/v1/sync/*| API
    API <--> DB[("PostgreSQL 17<br/>pgvector · pg_trgm · Revisions")]
    API <--> OLL["Ollama (Local)<br/>bge-m3 · qwen2.5:7b"]
```

When Claude edits a page:

1. **Same revision pipeline:** The server writes a full snapshot into `page_revisions` (`source = "mcp"`), increments the page's `rev`, and assigns an increasing global `seq` cursor.
2. **Automatic re-indexing (~2 s):** A background worker splits updated Markdown into heading-aware chunks (without ever breaking inside a fenced code block) and refreshes PostgreSQL full-text vectors (`tsvector` + `pg_trgm`) and `bge-m3` embeddings in `pgvector`.
3. **Push-then-pull sync:** Your macOS and Android devices sync on launch, ~2 s after edits, every 60 s in the foreground, when connectivity returns, and every 15 minutes in the background on Android via `WorkManager`. Clients pull everything newer than their local `seq` cursor.
4. **Offline-safe three-way merge:** Edited the same note offline on your laptop while Claude updated another section? On reconnect, the server runs a line-based three-way merge against your `base_rev`. Non-overlapping changes merge cleanly into one page; overlapping edits to the same lines preserve both by creating a `<title> (conflict copy)` page flagged with a **Conflict** badge so nothing is ever lost.

---

## Privacy & Control

Your notes stay on infrastructure you control, with clear boundaries around what runs locally and what an external AI can touch:

- **Self-hosted storage & search:** All pages, revision history, full-text indexes, and `pgvector` embeddings live in PostgreSQL 17 on your own server (bound to localhost port `5433` only).
- **Local models by default via Ollama:** Built-in hybrid search (`bge-m3` 1024-dim embeddings), RAG Q&A (`qwen2.5:7b`), related-page discovery, and editor AI rewrites run on your own machine through Ollama—zero third-party LLM API calls required.
- **Scoped, revocable AI tokens (`nsk_…`):** Grant Claude Code, Claude Desktop, or scripts individual personal API tokens from **Settings → AI access** in either app. Tokens are shown once, stored hashed on the server, track `last_used_at`, and can be revoked individually at any time.
- **Built for private networks:** The server runs plain HTTP on port `8800` inside a private network such as [Tailscale](https://tailscale.com) rather than on the public internet. Registration locks automatically after the first account is created (`ALLOW_REGISTRATION=false`), passwords use Argon2id, and clients use 1-hour JWTs with rotating 90-day refresh tokens stored in the macOS Keychain and Android Keystore-backed encrypted storage.
- **Offline-first local databases:** Full copies of your notes live locally in SQLite (macOS) and Room (Android) with local FTS search—your apps remain fast and fully editable with zero network connection.

---

## Built-In AI & Native Apps

Even without an external MCP client, NotesSync AI ships two native clients built against one shared specification ([`docs/CONTRACT.md`](docs/CONTRACT.md)):

| Platform | Stack | Local Storage & Offline Search | AI & MCP Features |
|---|---|---|---|
| **macOS** (`apps/macos/`) | SwiftUI + AppKit, zero third-party dependencies, Apple Silicon (macOS 14+) | SQLite + FTS5, Keychain auth | `⌥⌘I` Ask AI panel, 10 AI rewrite actions, Related pages, **one-click "Connect Claude Code on this Mac"** |
| **Android** (`apps/android/`) | Kotlin + Jetpack Compose (Material 3), Android 10+ | Room + FTS4, WorkManager (15 min sync), Keystore-backed crypto | Ask AI screen with scoped citations, 10 AI rewrite actions, Related pages, **AI access** token manager & MCP snippet copy |

### Workspace & Block Editor
A calm, distraction-free block editor over a canonical Markdown subset: headings (`# `–`### `), paragraphs, nested bullet/numbered/to-do lists, quotes, GitHub-style callouts (`[!NOTE]`, `[!TIP]`, `[!IMPORTANT]`, `[!WARNING]`, `[!CAUTION]`), fenced code blocks, dividers, URL image previews, inline formatting (`⌘B`, `⌘I`, `⌘E`, `⇧⌘X`, `⌘K`), `/` slash menu, and `[Title](page://<id>)` internal page links.

<p align="center">
  <img src="docs/images/mac-page.png" alt="NotesSync AI macOS block editor and sidebar page tree" width="820" />
</p>

### Ask AI With Citations & AI Actions
Ask questions across **All notes** or scoped to **This page** (and its sub-pages). Answers return from your local `qwen2.5:7b` model with clickable `[1]` `[2]` citations, source previews, and one-click **Insert into page** or **Copy**. Select any block or run the sparkles / `/` menu on a whole page for 10 rewrite actions: **Summarize**, **Improve**, **Fix grammar**, **Shorter**, **Longer**, **Continue writing**, **Action items**, **Explain**, **Translate**, or a **Custom** instruction.

<p align="center">
  <img src="docs/images/mac-ai.png" alt="NotesSync AI Ask AI panel showing cited sources and offline fallback state" width="820" />
</p>

### Instant Search (`⌘K`) & Safe Trash
Online, search blends PostgreSQL full-text search, `pg_trgm` fuzzy matching, and `bge-m3` semantic similarity using reciprocal rank fusion (`k = 60`). Offline, both apps switch seamlessly to SQLite FTS5 / Room FTS4. Deleting a page moves it to **Trash** so subtrees can be restored intact anytime—or deleted forever.

<p align="center">
  <img src="docs/images/mac-switcher.png" alt="NotesSync AI Cmd+K quick switcher" width="48%" />
  <img src="docs/images/mac-trash.png" alt="NotesSync AI Trash view with Restore and Delete forever" width="48%" />
</p>

---

## Setup

### 1. Run the Server & Local Models

Requirements: Docker with Compose, and [Ollama](https://ollama.com) running on the host machine.

Pull the embedding and chat models:

```bash
ollama pull bge-m3
ollama pull qwen2.5:7b
```

Configure `server/.env` (set `POSTGRES_PASSWORD` and generate `JWT_SECRET` with `openssl rand -hex 32`) and start the stack:

```bash
cd server && cp .env.example .env && docker compose up -d --build
```

Verify the database and Ollama are both healthy:

```bash
curl http://localhost:8800/api/v1/health
# {"status":"ok","version":"0.1.0","db":true,"ollama":true}
```

> [!NOTE]
> The API listens on port `8800`. Keep the server on a private network such as Tailscale rather than exposing plain HTTP directly to the internet. See [`server/README.md`](server/README.md) for environment variables, backups (`pg_dump`), and the `app.cli` admin commands.

### 2. Install the Apps (`v0.1.0`)

Prebuilt binaries are published on the [**v0.1.0 Release**](https://github.com/OpenVibes/notessync-ai/releases/tag/v0.1.0):

- **macOS (`NotesSync-AI-0.1.0.dmg`):** Requires macOS 14+ on Apple Silicon. Drag **NotesSync AI** to Applications. Because the release is ad-hoc signed and not notarized, right-click the app and choose **Open** on first launch.
- **Android (`NotesSync-AI-0.1.0.apk`):** Requires Android 10+. Open the APK on your device and allow installation from that source.

On first launch, enter your server URL (for example `http://my-server:8800`) and create your account.

### 3. Connect Your AI (MCP)

#### Option A: One-Click Setup from macOS
1. Open **Settings → AI access** (`⌘,`).
2. Enter a token name (e.g. `Claude on Mac`) and click **Create token**.
3. Click **Connect Claude Code on this Mac**—the app runs `claude mcp add --scope user` directly as a subprocess without putting your `nsk_` token into shell history.

#### Option B: Claude Code CLI (from any machine)
Create a token in either app's **Settings → AI access** (or via CLI: `docker compose exec api python -m app.cli create-token <username> "Claude Code"`), then register the MCP server:

```bash
claude mcp add --transport http notessync http://my-server:8800/mcp --header "Authorization: Bearer nsk_..."
```

Start a Claude Code session and run `/mcp` to verify all 14 tools are live.

<details>
<summary>Option C: Claude Desktop configuration (<code>claude_desktop_config.json</code>)</summary>

Add the following to `claude_desktop_config.json` (`~/Library/Application Support/Claude/claude_desktop_config.json` on macOS, `~/.config/Claude/claude_desktop_config.json` on Linux, or `%APPDATA%\Claude\claude_desktop_config.json` on Windows), then restart Claude Desktop:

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

See [`docs/MCP.md`](docs/MCP.md) for details on TLS termination and Remote MCP options.

</details>

---

## Building & Testing From Source

| Component | Requirements | Commands |
|---|---|---|
| **Server** | Docker with Compose | `cd server && docker compose up -d --build`<br />Tests: `docker compose exec api python -m pytest` |
| **macOS** | macOS 14+ (Apple Silicon), Swift 6 / Xcode | `cd apps/macos && swift test`<br />Package `.app` & `.dmg`: `apps/macos/build.sh` |
| **Android** | JDK 21, Android SDK (platform 35, build-tools 36) | `apps/android/build.sh test`<br />`apps/android/build.sh debug` / `apps/android/build.sh release` |

Release Android builds read signing credentials from `apps/android/keystore/keystore.properties` (you can generate a keystore with `apps/android/make-key.sh`).

---

## Documentation

- [`docs/CONTRACT.md`](docs/CONTRACT.md) — Shared spec for the data model, Markdown subset, auth, push/pull sync, search, and MCP
- [`docs/MCP.md`](docs/MCP.md) — MCP authentication, client configurations, and tool-call payloads
- [`server/README.md`](server/README.md) — Server configuration, CLI tools, backups, and `pytest` suite
- [`apps/macos/README.md`](apps/macos/README.md) — macOS architecture, shortcuts, live tests, and packaging

## License

[MIT](LICENSE)
