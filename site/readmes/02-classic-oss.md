<div align="center">

# NotesSync AI

**A self-hosted, offline-first, Notion-style notes workspace with hybrid search, local AI, native macOS & Android apps, and a built-in MCP server.**

[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)](LICENSE)
[![Release v0.1.0](https://img.shields.io/badge/Release-v0.1.0-blue.svg)](https://github.com/OpenVibes/notessync-ai/releases/tag/v0.1.0)
![macOS 14+ Apple Silicon](https://img.shields.io/badge/macOS-14%2B_Apple_Silicon-000000?logo=apple&logoColor=white)
![Android 10+](https://img.shields.io/badge/Android-10%2B-3DDC84?logo=android&logoColor=white)
![FastAPI Python 3.13](https://img.shields.io/badge/FastAPI-Python_3.13-009688?logo=fastapi&logoColor=white)
![PostgreSQL 17 pgvector](https://img.shields.io/badge/PostgreSQL_17-pgvector-4169E1?logo=postgresql&logoColor=white)
![Ollama Local AI](https://img.shields.io/badge/Ollama-Local_AI-1A1A1A)
![MCP 14 Tools](https://img.shields.io/badge/MCP-14_Tools-6E40C9)

[Features](#features) · [Screenshots](#screenshots) · [Architecture](#architecture-overview) · [Installation](#installation) · [MCP Setup](#mcp-setup) · [Building](#building-from-source) · [Contract](docs/CONTRACT.md)

</div>

---

NotesSync AI brings together a FastAPI + PostgreSQL/pgvector sync backend, native macOS (SwiftUI) and Android (Jetpack Compose) clients, local LLM inference through [Ollama](https://ollama.com), and a Streamable HTTP [Model Context Protocol (MCP)](docs/MCP.md) endpoint. Every component is implemented against a single shared specification in [`docs/CONTRACT.md`](docs/CONTRACT.md).

## Table of Contents

- [Features](#features)
- [Screenshots](#screenshots)
- [Architecture Overview](#architecture-overview)
- [Installation](#installation)
  - [Server (Docker Compose)](#server-docker-compose)
  - [macOS App](#macos-app)
  - [Android App](#android-app)
- [Configuration](#configuration)
- [MCP Setup](#mcp-setup)
  - [1. Create a Personal API Token](#1-create-a-personal-api-token)
  - [2. Connect Claude Code](#2-connect-claude-code)
  - [3. Connect Claude Desktop](#3-connect-claude-desktop)
  - [4. Available MCP Tools](#4-available-mcp-tools)
- [Building from Source](#building-from-source)
- [Testing](#testing)
- [Project Structure](#project-structure)
- [Roadmap and Known Limitations](#roadmap-and-known-limitations)
- [Contributing](#contributing)
- [License](#license)

---

## Features

### Block Editor & Workspace Organization
- **Hierarchical Pages**: Organize notes with emoji icons, nested sub-pages (`parent_id`), Favorites, and a recoverable Trash (trashing a page hides its subtree; restoring brings it back).
- **Contract-Driven Markdown Subset**: Rich block editing over headings (`#`, `##`, `###`), paragraphs, nested bullet/numbered/to-do lists, quotes, GitHub-style callouts (`[!NOTE]`, `[!TIP]`, `[!IMPORTANT]`, `[!WARNING]`, `[!CAUTION]`), fenced code blocks, dividers (`---`), URL images, and raw-text GFM tables.
- **Inline Formatting & Linking**: Supports `**bold**`, `*italic*`, `` `code` ``, `~~strike~~`, web links, and cross-page links (`[Title](page://<page-id>)`). On macOS, inline markers stay hidden until the caret touches them so edits round-trip cleanly.
- **Fast Authoring**: Typing shortcuts (`# `, `- `, `1. `, `[] `, `> `, ```` ``` ````, `---`) and a filterable `/` slash menu across both apps.

### Offline-First Sync & Conflict Resolution
- **Local-First Persistence**: All edits save immediately to local SQLite (WAL + FTS5 on macOS) or Room (SQLite + FTS4 on Android) and work fully offline after initial login.
- **Push-Then-Pull Protocol**: Clients track per-page `base_rev`, `dirty`, and `local_version` state against server-assigned `rev` and monotonic `seq` cursors.
- **Three-Way Merge & Conflict Copies**: Concurrent edits from different devices are merged line-by-line on the server (`merge3`). Overlapping edits preserve the server version and create a sibling `"<title> (conflict copy)"` page flagged with a Conflict badge.
- **Background Sync**: Syncs at launch/login, ~2 s after edits, every 60 s in the foreground, on network reconnection, manually (`⌘R` on macOS / "Sync now"), and periodically every 15 minutes on Android via WorkManager.
- **Revision Audit Trail**: Server stores full `page_revisions` history recording device IDs and edit sources (`app`, `mcp`, `ai`, `api`).

### Hybrid Search & Local AI
- **Markdown-Aware Chunking**: Background worker (debounced ~2 s) splits pages by heading path and block boundaries—never splitting inside a code fence—into ~1200-character chunks (hard max 2000) with ~150-character overlap.
- **Hybrid Search (RRF)**: Combines PostgreSQL full-text search (`tsvector` with `simple` + `unaccent`, weighted title/headings/body), `pg_trgm` fuzzy title matching, and `bge-m3` embeddings (1024-dim pgvector cosine HNSW index) using reciprocal rank fusion (`k = 60`). Falls back gracefully to keyword search if Ollama is unavailable, and to local FTS5/FTS4 when offline.
- **Ask AI with Citations**: Retrieval-augmented Q&A (`qwen2.5:7b`) scoped to *All notes* or a specific page subtree, returning Markdown answers with numbered `[1]` source citations (supports SSE streaming).
- **AI Rewrite Actions & Related Pages**: Run `summarize`, `improve`, `fix_grammar`, `shorter`, `longer`, `continue`, `action_items`, `explain`, `translate`, or `custom` instructions on a page or selection, and discover semantically nearest **Related pages**.

### Built-in MCP Server & Auth
- **Streamable HTTP `/mcp`**: 14 tools enabling Claude Code, Claude Desktop, and other MCP clients to search, read, create, atomically edit (`edit_page`), organize, and query notes alongside your devices.
- **Account & Token Security**: Argon2id password hashing, short-lived HS256 access JWTs with rotating 90-day refresh tokens (stored in macOS Keychain / Android Keystore `AES/GCM/NoPadding`), login rate limiting (5 failures per 15 min), single-owner registration lock by default (`ALLOW_REGISTRATION=false`), and revocable `nsk_…` personal API tokens stored hashed in PostgreSQL.

---

## Screenshots

<table>
  <tr>
    <td width="50%" valign="top">
      <img src="docs/images/mac-page.png" alt="NotesSync AI block editor and sidebar page tree" width="100%">
      <br>
      <sub><b>Block Editor &amp; Page Tree</b> — Sidebar navigation with Favorites, nested pages, conflict badges, inline formatting, to-do lists, quotes, and callouts.</sub>
    </td>
    <td width="50%" valign="top">
      <img src="docs/images/mac-ai.png" alt="NotesSync AI Ask AI panel with cited sources" width="100%">
      <br>
      <sub><b>Ask AI Panel</b> — Query the current page or all notes with numbered <code>[1]</code>/<code>[2]</code> source citations, copy/insert actions, and Related Pages.</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <img src="docs/images/mac-switcher.png" alt="NotesSync AI Cmd+K quick switcher" width="100%">
      <br>
      <sub><b>Quick Switcher (⌘K)</b> — Instant keyboard-driven navigation and hybrid/FTS5 search across pages and parent breadcrumbs.</sub>
    </td>
    <td width="50%" valign="top">
      <img src="docs/images/mac-trash.png" alt="NotesSync AI Trash view" width="100%">
      <br>
      <sub><b>Trash &amp; Recovery</b> — Restore trashed pages (along with their sub-pages) or permanently purge them across synced devices.</sub>
    </td>
  </tr>
</table>

---

## Architecture Overview

```mermaid
flowchart LR
    Mac["macOS App (SwiftUI + SQLite FTS5)"]
    Android["Android App (Compose + Room FTS4)"]
    MCPClient["MCP Clients (Claude Code / Desktop)"]

    subgraph Server["Self-Hosted NotesSync Server (Port 8800)"]
        API["FastAPI + Sync & AI Routers (/api/v1)"]
        MCP["Built-in MCP Server (/mcp)"]
        Worker["Background Indexer (~2s debounce)"]
        API --> Worker
        MCP --> Worker
    end

    PG[("PostgreSQL 17 (pgvector + FTS + pg_trgm)")]
    Ollama["Ollama (bge-m3 + qwen2.5:7b)"]

    Mac -->|"HTTP /api/v1 (Bearer JWT)"| API
    Android -->|"HTTP /api/v1 (Bearer JWT)"| API
    MCPClient -->|"Streamable HTTP /mcp (Bearer nsk_...)"| MCP

    API --> PG
    MCP --> PG
    Worker --> PG
    Worker -->|"Embeddings (1024-dim)"| Ollama
    API -->|"Ask AI & Rewrite"| Ollama
```

1. **Single Contract (`docs/CONTRACT.md`)**: Defines the REST surface (`/api/v1/*`), `/mcp` tool behaviors, UTC RFC 3339 timestamps, client-generated UUID v4 page IDs, canonical Markdown parsing/serialization, and sync invariants.
2. **Sync Engine**: Clients push batches (up to 100 full page payloads) and pull changes (`limit` up to 500) where `seq > cursor`. If `base_rev` lags behind the server's `rev`, the server merges non-conflicting fields and runs a line-level three-way content merge against revision history.
3. **Indexing & AI**: Writes from either `/api/v1/sync/push` or `/mcp` go through the same page service, creating a `page_revisions` row, bumping `rev`/`seq`, and enqueueing background chunking + embedding generation via Ollama.
4. **Private-Network Deployment**: Clients communicate over plain HTTP on a private network (such as [Tailscale](https://tailscale.com)) rather than exposing port `8800` directly to the public internet. PostgreSQL is bound exclusively to `127.0.0.1:5433`.

---

## Installation

Pre-built binaries for macOS and Android are available on the [v0.1.0 Release page](https://github.com/OpenVibes/notessync-ai/releases/tag/v0.1.0).

### Server (Docker Compose)

**Requirements:**
- Docker with Docker Compose
- [Ollama](https://ollama.com) running on the host with the default embedding and chat models pulled:

```bash
ollama pull bge-m3
ollama pull qwen2.5:7b
```

**Start the server:**

1. Clone the repository and configure `server/.env` (set a strong `POSTGRES_PASSWORD` and generate `JWT_SECRET` with `openssl rand -hex 32`):

```bash
git clone https://github.com/OpenVibes/notessync-ai.git
cd notessync-ai
cd server && cp .env.example .env && docker compose up -d --build
```

> **Note:** Make sure to edit `server/.env` before deploying in practice so `POSTGRES_PASSWORD` (including inside `DATABASE_URL`) and `JWT_SECRET` are set to strong random values rather than the `.env.example` placeholders.

2. Verify that the API, PostgreSQL, and Ollama are reachable (Alembic migrations run automatically on container startup):

```bash
curl http://127.0.0.1:8800/api/v1/health
```

Expected response:

```json
{"status":"ok","version":"0.1.0","db":true,"ollama":true,"index_pending":0}
```

3. Create your account either from the app's login screen (**Create account**, enabled automatically when the database has zero users) or via the server CLI inside `server/`:

```bash
docker compose exec api python -m app.cli create-user <username>
```

<details>
<summary>Database Backup &amp; Restore (<code>pg_dump</code> / <code>pg_restore</code>)</summary>

PostgreSQL persists data in the `notessync_pgdata` Docker volume. Run from `server/`:

```bash
# Back up to a compressed custom-format dump
docker compose exec -T db sh -c 'pg_dump -U "$POSTGRES_USER" -d "$POSTGRES_DB" -Fc' > notessync_$(date +%Y%m%d_%H%M%S).dump

# Restore from a dump into a running db container
docker compose exec -T db sh -c 'pg_restore -U "$POSTGRES_USER" -d "$POSTGRES_DB" --clean --if-exists' < notessync_backup.dump
```

</details>

### macOS App

- **Requirements:** macOS 14 or later on Apple silicon.
- **Download:** Grab `NotesSync-AI-0.1.0.dmg` from [Release v0.1.0](https://github.com/OpenVibes/notessync-ai/releases/tag/v0.1.0).
- **Install:** Open the DMG and drag **NotesSync AI** to **Applications**.
- **First Launch:** Because the v0.1.0 DMG is ad-hoc signed and not notarized, right-click **NotesSync AI.app** and choose **Open** on first launch (or run `xattr -dr com.apple.quarantine "/Applications/NotesSync AI.app"`).
- **Connect:** Enter your server URL (for example `http://my-server:8800`) and create an account or log in. Local notes are stored in `~/Library/Application Support/NotesSync AI/notes.sqlite` and tokens are stored in the login Keychain (`com.openvibes.notessync`).

<details>
<summary>macOS Keyboard Shortcuts</summary>

| Shortcut | Action |
|---|---|
| `⌘K` | Search / Quick Switcher (links selection when text is selected) |
| `⌘N` / `⇧⌘N` | New page / New sub-page |
| `⌘[` / `⌘]` | Navigate back / forward |
| `⌥⌘I` | Toggle Ask AI panel |
| `⇧⌘A` | Ask AI (focuses question field) |
| `⌘R` | Sync now |
| `⌘B` `⌘I` `⌘E` `⇧⌘X` | Bold, italic, inline code, strikethrough |
| `/` | Open block & AI slash menu |
| `Tab` / `⇧Tab` | Indent / outdent list item |
| `⌘Z` / `⇧⌘Z` | Undo / redo (text and block operations) |
| `⌘,` | Open Settings |

</details>

### Android App

- **Requirements:** Android 10 or later (API level 29+).
- **Download:** Grab `NotesSync-AI-0.1.0.apk` from [Release v0.1.0](https://github.com/OpenVibes/notessync-ai/releases/tag/v0.1.0).
- **Install:** Open the APK on your device and allow installation from that source when prompted.
- **Connect:** Enter your server URL (for example `http://my-server:8800`) and create an account or log in. Notes are cached locally in Room (`notessync.db`) and tokens are encrypted using the Android Keystore (`AES/GCM/NoPadding`).

---

## Configuration

### Server Environment Variables (`server/.env`)

| Variable | Purpose | Default / Example |
|---|---|---|
| `POSTGRES_USER` | PostgreSQL user for Compose `db` service | `notessync` |
| `POSTGRES_PASSWORD` | PostgreSQL password (required in `.env`) | — |
| `POSTGRES_DB` | Primary PostgreSQL database name | `notessync` |
| `DATABASE_URL` | Async SQLAlchemy connection string | `postgresql+asyncpg://notessync:<pw>@127.0.0.1:5433/notessync` |
| `JWT_SECRET` | HS256 signing secret (`openssl rand -hex 32`, min 16 chars) | — |
| `ALLOW_REGISTRATION` | Allow `/api/v1/auth/register` after the first user exists | `false` |
| `ACCESS_TOKEN_TTL` | Access JWT lifetime in seconds | `3600` |
| `REFRESH_TOKEN_TTL_DAYS` | Rotating refresh token lifetime in days | `90` |
| `OLLAMA_URL` | Ollama base URL reachable from the API container | `http://127.0.0.1:11434` |
| `EMBED_MODEL` | Embedding model name in Ollama (1024 dims) | `bge-m3` |
| `LLM_MODEL` | Chat/LLM model name in Ollama | `qwen2.5:7b` |
| `PORT` | HTTP listen port for Uvicorn | `8800` |
| `LOG_LEVEL` | Python logging level (`DEBUG`, `INFO`, `WARNING`, `ERROR`) | `INFO` |

<details>
<summary>Additional Tuning Settings (<code>server/app/config.py</code>)</summary>

| Variable | Purpose | Default |
|---|---|---|
| `EMBED_DIM` | Expected embedding vector dimension | `1024` |
| `LLM_NUM_CTX` | Context window passed to Ollama LLM requests | `16384` |
| `INDEX_DEBOUNCE_SECONDS` | Background re-index debounce after page edits | `2.0` |
| `INDEX_POLL_INTERVAL_SECONDS` | Index queue polling interval | `0.5` |
| `OLLAMA_EMBED_TIMEOUT_SECONDS` | Timeout for Ollama embedding requests | `30.0` |
| `OLLAMA_LLM_TIMEOUT_SECONDS` | Timeout for Ollama chat/transform requests | `120.0` |
| `EMBED_CACHE_SIZE` | LRU cache size for query embeddings | `512` |

</details>

### Server CLI (`server/`)

Run administrative tasks inside the running `api` container:

```bash
# Create a user (interactive prompt or --password-stdin)
docker compose exec api python -m app.cli create-user <username> [--password-stdin]

# Create a non-expiring personal API token (nsk_...)
docker compose exec api python -m app.cli create-token <username> "Claude Code"

# Enqueue unindexed pages (or every non-purged page with --all)
docker compose exec api python -m app.cli reindex [--all]
```

---

## MCP Setup

NotesSync AI mounts an MCP server at `/mcp` over **Streamable HTTP**. Any write through MCP creates a `page_revisions` record (`source = "mcp"`), increments `rev` and `seq`, triggers background indexing, and syncs automatically to macOS and Android.

### 1. Create a Personal API Token

Personal API tokens (`nsk_…`) are stored hashed, do not expire, and can be revoked individually:
- **In the macOS or Android app:** Open **Settings → AI access**, create a token, and copy the setup snippet.
- **Via Server CLI:** Run `docker compose exec api python -m app.cli create-token <username> "Claude Code"` from `server/`.
- **Via REST API:** Authenticate with `POST /api/v1/auth/login` and create a token with `POST /api/v1/tokens`.

### 2. Connect Claude Code

On macOS, **Settings → AI access** includes a one-click **Connect Claude Code on this Mac** button right after creating a token. From any terminal, run:

```bash
claude mcp add --transport http notessync http://my-server:8800/mcp --header "Authorization: Bearer nsk_..."
```

Verify inside Claude Code with `/mcp`.

### 3. Connect Claude Desktop

Add an entry to `claude_desktop_config.json` (`~/Library/Application Support/Claude/claude_desktop_config.json` on macOS, `~/.config/Claude/claude_desktop_config.json` on Linux, `%APPDATA%\Claude\claude_desktop_config.json` on Windows) using `mcp-remote`:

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

> `--allow-http` is required by `mcp-remote` for non-`localhost` plain HTTP servers inside a private network (omit it if you terminate TLS in front of port `8800`, e.g. with `tailscale serve`).

### 4. Available MCP Tools

| Tool | Inputs | Description |
|---|---|---|
| `list_pages` | `parent_id?`, `include_trash?` | List direct children (or top-level pages) with icon, title, child count, and `updated_at`. |
| `get_page_tree` | `root_id?`, `max_depth?` | Return an indented outline of active pages with UUIDs. |
| `search_notes` | `query`, `mode?`, `limit?` | Run `hybrid`, `keyword`, or `semantic` search returning page IDs, heading paths, scores, and snippets. |
| `read_page` | `page_id`, `with_line_numbers?` | Read page metadata (`rev`, `parent_id`, `updated_at`), child list, and full Markdown content. |
| `create_page` | `title`, `content?`, `parent_id?`, `icon?` | Create a new page and return its `id` and `rev`. |
| `update_page` | `page_id`, `title?`, `content?`, `icon?`, `is_favorite?`, `expected_rev?` | Replace specified page fields, with optional optimistic concurrency check (`expected_rev`). |
| `edit_page` | `page_id`, `edits`, `expected_rev?` | Atomically apply ordered `{old_text, new_text}` edits; each `old_text` must match exactly once. |
| `append_to_page` | `page_id`, `content`, `under_heading?` | Append Markdown to the end of a page or under a specific heading section. |
| `move_page` | `page_id`, `new_parent_id?`, `after_page_id?` | Reparent and/or reorder a page among siblings (rejects cycles). |
| `delete_page` | `page_id`, `permanent?` | Move a page to Trash, or purge the page and its subtree when `permanent=true`. |
| `restore_page` | `page_id` | Restore a trashed page from Trash. |
| `list_recent` | `limit?` | List the most recently updated active pages. |
| `find_related` | `page_id`, `limit?` | Find semantically similar pages using pgvector embeddings. |
| `ask_notes` | `question`, `page_id?` | Server-side RAG answer grounded in notes (or scoped to `page_id`'s subtree) with `[n]` citations. |

See [`docs/MCP.md`](docs/MCP.md) for JSON request examples and workflow details.

---

## Building from Source

| Component | Prerequisites | Build Commands | Output |
|---|---|---|---|
| **Server** | Docker & Docker Compose | `cd server && docker compose up -d --build` | `api` & `db` containers |
| **macOS** | macOS 14+ (Apple silicon), Swift 6 toolchain (Xcode or Command Line Tools); Pillow if regenerating `AppIcon.icns` | `cd apps/macos && swift build`<br>`apps/macos/build.sh` | `apps/macos/dist/NotesSync AI.app`<br>`apps/macos/dist/NotesSync-AI-0.1.0.dmg` |
| **Android** | JDK 21, Android SDK (compileSdk 35, build-tools 36.0.0) | `apps/android/build.sh debug`<br>`apps/android/build.sh release` | `apps/android/app/build/outputs/apk/debug/app-debug.apk`<br>`apps/android/dist/NotesSync-AI-0.1.0.apk` |

### Android Release Signing

Release APKs are signed with a keystore configured in `apps/android/keystore/keystore.properties` (`storeFile`, `storePassword`, `keyAlias`, `keyPassword`), which is gitignored. Generate a local signing key once before running `apps/android/build.sh release`:

```bash
apps/android/make-key.sh
```

Back up `apps/android/keystore/` if you plan to ship updates over an existing APK installation.

---

## Testing

All components validate against their own unit/integration suites as well as the shared Markdown round-trip fixtures in [`docs/fixtures/markdown/`](docs/fixtures/markdown/).

### Server (`pytest`)

Runs against a dedicated `notessync_test` database on the Compose `db` service (created automatically by `server/tests/conftest.py`):

```bash
cd server && docker compose exec api python -m pytest
```

Covers authentication, sync push/pull and three-way merge edge cases, page services, Markdown-aware chunking, hybrid search, AI endpoints, MCP tools, CLI commands, and health checks.

### macOS (`swift test`)

Runs offline unit tests in `NotesSyncCoreTests` (Markdown fixtures, fuzzing, inline spans, block operations, SQLite + FTS5 store, API client, sync engine, and sync coordinator):

```bash
cd apps/macos && swift test
```

Additional development and live-server verification tools documented in [`apps/macos/README.md`](apps/macos/README.md):

```bash
# Live integration tests against a running server (registers a temporary test user)
cd apps/macos && NOTESSYNC_LIVE_URL=http://my-server:8800 swift test --filter LiveServerTests

# Headless snapshot render or automated UI editor self-test
cd apps/macos && NOTESSYNC_SNAPSHOT=/tmp/shot.png .build/debug/NotesSync
cd apps/macos && NOTESSYNC_SELFTEST=1 .build/debug/NotesSync
```

### Android (`Gradle / JUnit`)

Runs `:markdown:test` (including byte-for-byte verification of `docs/fixtures/markdown/`) and `:app:testDebugUnitTest` (MockWebServer API client, sync engine, page tree helper, and editor state machine):

```bash
apps/android/build.sh test
```

---

## Project Structure

```text
notessync-ai/
├── README.md
├── LICENSE
├── docs/
│   ├── CONTRACT.md                      # Shared spec across server, clients, and MCP
│   ├── MCP.md                           # MCP setup & tool call guide
│   ├── fixtures/markdown/               # Shared byte-for-byte Markdown round-trip fixtures
│   └── images/                          # UI screenshots (mac-page, mac-ai, mac-switcher, mac-trash)
├── server/
│   ├── README.md
│   ├── Dockerfile
│   ├── docker-compose.yml               # pgvector/pgvector:pg17 + FastAPI api service
│   ├── pyproject.toml                   # Python 3.13 dependencies & pytest config
│   ├── .env.example
│   ├── alembic.ini
│   ├── alembic/                         # Database schema migrations
│   ├── app/
│   │   ├── main.py                      # FastAPI app, middleware, lifespan, /mcp mount
│   │   ├── config.py                    # Pydantic settings
│   │   ├── db.py                        # Async SQLAlchemy engine & sessions
│   │   ├── deps.py                      # Auth & settings dependencies
│   │   ├── models.py                    # ORM models (users, pages, revisions, chunks, tokens)
│   │   ├── schemas.py                   # Pydantic request/response schemas
│   │   ├── errors.py                    # Standardized error codes & handlers
│   │   ├── logging.py
│   │   ├── cli.py                       # create-user, create-token, reindex CLI
│   │   ├── mcp_server.py                # 14 Streamable HTTP MCP tools
│   │   ├── routers/                     # auth, sync, pages, search_ai, health
│   │   └── services/                    # auth, pages, merge, chunker, indexer, search, ai, ollama
│   └── tests/                           # pytest suite (auth, sync, merge, chunker, search/AI, MCP, CLI)
└── apps/
    ├── macos/
    │   ├── Package.swift                # Swift 6 package (NotesSyncCore + NotesSync)
    │   ├── build.sh                     # Release build, ad-hoc sign, DMG packaging
    │   ├── make-icon.py                 # AppIcon generator
    │   ├── README.md
    │   ├── Sources/NotesSyncCore/       # Models, Markdown, InlineMarkdown, BlockOps, SQLite/FTS5, SyncEngine, APIClient
    │   ├── Sources/NotesSync/           # SwiftUI/AppKit app (Editor/, AI/, Views/, AppModel)
    │   └── Tests/NotesSyncCoreTests/    # Core & live-server test suites
    └── android/
        ├── build.sh                     # Wrapper for test / debug / release APK builds
        ├── make-key.sh                  # Release keystore generator
        ├── build.gradle.kts
        ├── settings.gradle.kts
        ├── gradle/libs.versions.toml
        ├── markdown/                    # Pure-Kotlin Markdown parser, serializer, inline & block ops + tests
        └── app/
            ├── build.gradle.kts         # Compose, Room, WorkManager, OkHttp, Coil config
            ├── schemas/                 # Exported Room database schemas
            └── src/
                ├── main/kotlin/com/openvibes/notessync/
                │   ├── MainActivity.kt
                │   ├── NotesSyncApp.kt
                │   ├── data/local/      # Room database (PageEntity, PageFtsEntity), KeystoreCrypto, SessionStore
                │   ├── data/remote/     # OkHttp API client & kotlinx.serialization models
                │   ├── data/repository/ # PageRepository & PageTreeHelper
                │   ├── data/sync/       # SyncEngine, SyncCoordinator, SyncWorker (WorkManager)
                │   └── ui/              # Compose screens (home, editor, search, ai, trash, settings, auth)
                └── test/                # JUnit unit tests (ApiClientTest, SyncEngineTest, EditorStateMachineTest)
```

---

## Roadmap and Known Limitations

Known limitations in `v0.1.0` documented in [`docs/CONTRACT.md`](docs/CONTRACT.md) and [`apps/macos/README.md`](apps/macos/README.md):

- **Images**: Rendered from remote URLs only in v1; binary file/image uploads and server attachment storage are not yet supported.
- **Tables**: GFM pipe tables are stored and edited as raw Markdown text in v1.
- **Markdown Subset**: Unrecognized constructs (such as `*` bullets, setext headings, or raw HTML) round-trip verbatim as plain paragraphs.
- **macOS Block Selection & Drag Handles**: Each editor block uses its own `NSTextView`, so text selection (`⌘A`) is scoped to a single block (AI selection actions operate per block; whole-page actions cover the entire note). Reordering blocks within a page uses cut/paste; drag-and-drop in the sidebar reorders and nests pages.
- **macOS Signing & Notarization**: Distributed builds are ad-hoc signed rather than notarized, requiring manual Gatekeeper approval on first launch; rebuilding the app changes its signature and triggers a one-time Keychain access prompt.
- **Plain HTTP Transport**: Designed for private networks (such as Tailscale) or deployment behind a TLS proxy (such as `tailscale serve`); do not expose unencrypted port `8800` to the public internet.
- **Ollama Requirement for AI**: Ask AI, AI rewrite actions, Related Pages, and semantic vector indexing require a reachable Ollama instance; offline and non-Ollama setups continue working with local FTS and server keyword search.

---

## Contributing

Contributions are welcome! Because NotesSync AI spans a Python backend, Swift macOS app, Kotlin Android app, and MCP server:

1. **Start with the Contract**: Read [`docs/CONTRACT.md`](docs/CONTRACT.md) before modifying API shapes, sync semantics, or Markdown behavior. Update the contract first when changing shared behavior.
2. **Add Markdown Fixtures**: If you fix a Markdown parser or serializer edge case, add a `.md` fixture in [`docs/fixtures/markdown/`](docs/fixtures/markdown/) and verify byte-for-byte round-tripping across all implementations.
3. **Run Tests Locally**: Run `pytest`, `swift test`, and `apps/android/build.sh test` for the components you touch before opening a pull request at [`OpenVibes/notessync-ai`](https://github.com/OpenVibes/notessync-ai).
4. **Keep Secrets Local**: Never commit `.env` files, API tokens (`nsk_…`), or Android keystores (`*.jks`, `keystore.properties`).

---

## License

Released under the [MIT License](LICENSE). Copyright © 2026 OpenVibes.
