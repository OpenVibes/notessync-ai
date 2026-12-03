# NotesSync AI

A self-hosted, Notion-style notes app that works offline and that AI can read and edit.

- **Server** (`server/`): FastAPI + PostgreSQL (pgvector) on your own machine. It stores the notes,
  syncs them between devices, indexes them for search and answers questions about them with a
  local LLM through [Ollama](https://ollama.com).
- **macOS app** (`apps/macos/`): native SwiftUI app with a block editor, sidebar page tree,
  Cmd+K search, Ask AI and AI actions. Notes live in a local SQLite database and sync when the
  server is reachable.
- **Android app** (`apps/android/`): Kotlin + Jetpack Compose app with the same features, backed by
  Room. Works offline and syncs in the background with WorkManager.
- **MCP server** (built into the server at `/mcp`): lets Claude Code, Claude Desktop or any other
  MCP client search, read, create and edit your notes. Edits made by an AI show up on every device
  like any other edit.

All three parts follow one shared spec: [`docs/CONTRACT.md`](docs/CONTRACT.md).

## Features

- Pages with an emoji icon, a title and nested sub-pages; favorites; trash with restore.
- Block editor over a small Markdown subset: headings, paragraphs, bulleted, numbered and to-do
  lists, quotes, callouts, code blocks, dividers, images, inline bold/italic/code/strike/links.
  Markdown shortcuts (`# `, `- `, `1. `, `[] `, `> `, ```` ``` ````, `---`) and a `/` menu.
- Offline first: every edit is saved locally right away and pushed when the server is reachable.
  Concurrent edits from different devices are merged line by line (three-way merge); if two edits
  touch the same lines, the server keeps both and creates a "conflict copy" next to the page.
- Search: hybrid keyword + semantic search on the server (PostgreSQL full-text search, trigram
  matching for typos, `bge-m3` embeddings, merged with reciprocal rank fusion). Offline, the apps
  fall back to local full-text search.
- Notes are split into Markdown-aware chunks (by heading, never splitting a code block) and
  re-indexed in the background a couple of seconds after each change.
- Ask AI: questions over all notes or one page tree, answered from your notes with numbered
  citations. AI actions on a page or selection: summarize, improve, fix grammar, shorter, longer,
  continue writing, action items, translate, or a custom instruction. Related pages.
- Username + password accounts, short-lived access tokens with rotating refresh tokens, and
  personal API tokens (`nsk_…`) for AI agents, created and revoked from each app's settings.

## Architecture

```
 macOS app (SQLite + FTS5) ─┐                     ┌─ PostgreSQL 17 + pgvector
                            ├── HTTP /api/v1 ──► Server ┤
 Android app (Room + FTS4) ─┘                     └─ Ollama: bge-m3 (embeddings), qwen2.5:7b (LLM)
                                                   ▲
 Claude Code / Desktop ──── MCP (Streamable HTTP /mcp)
```

Sync is push-then-pull. Each client keeps, per page, the server revision it last saw and a
"dirty" flag; the server gives every change an increasing sequence number so clients only pull
what changed since their last cursor. Details are in [§5 of the contract](docs/CONTRACT.md).

## Running the server

Requirements: Docker with Compose, and Ollama on the same machine with the two models:

```bash
ollama pull bge-m3
```

```bash
ollama pull qwen2.5:7b
```

Then:

```bash
cd server
cp .env.example .env        # set POSTGRES_PASSWORD and JWT_SECRET (openssl rand -hex 32)
docker compose up -d --build
curl http://127.0.0.1:8800/api/v1/health
```

The API listens on port 8800. PostgreSQL is bound to `127.0.0.1:5433` only. Registration is open
only until the first account exists unless you set `ALLOW_REGISTRATION=true`. The apps talk plain
HTTP, so keep the server on a private network such as [Tailscale](https://tailscale.com) rather
than exposing it to the internet. See [`server/README.md`](server/README.md) for configuration,
the admin CLI, backups and tests.

## Installing the apps

Download from [Releases](../../releases):

- **macOS 14+ on Apple silicon** (`NotesSync-AI-<version>.dmg`): drag the app to Applications. The build is ad-hoc
  signed and not notarised, so the first time, right-click the app and choose **Open**.
- **Android** (`NotesSync-AI-<version>.apk`): open it on the phone and allow installing from that
  source. Requires Android 10 or later.

On first launch enter the server URL (for example `http://my-server:8800`), then create an
account or log in.

## Connecting an AI (MCP)

In either app open **Settings → AI access**, create a token and copy the setup command. For Claude
Code it looks like:

```bash
claude mcp add --transport http notessync http://my-server:8800/mcp --header "Authorization: Bearer nsk_..."
```

The macOS app can also run that command for you. The MCP server offers 14 tools: `list_pages`,
`get_page_tree`, `search_notes`, `read_page`, `create_page`, `update_page`, `edit_page`,
`append_to_page`, `move_page`, `delete_page`, `restore_page`, `list_recent`, `find_related` and
`ask_notes`. See [`docs/MCP.md`](docs/MCP.md) for Claude Desktop setup and examples.

## Building from source

| Part | Requirements | Commands |
|---|---|---|
| Server | Docker | `cd server && docker compose up -d --build`, tests: `docker compose exec api python -m pytest` |
| macOS | macOS 14+, Swift 6 toolchain (Xcode or Command Line Tools) | `cd apps/macos && swift test && ./build.sh` (writes `dist/*.app` and `dist/*.dmg`) |
| Android | JDK 21, Android SDK (platform 35, build-tools 36) | `cd apps/android && ./build.sh test`, `./build.sh debug`, `./build.sh release` |

Release APKs are signed with a key read from `apps/android/keystore/keystore.properties`
(`storeFile`, `storePassword`, `keyAlias`, `keyPassword`). It is not in the repository;
`apps/android/make-key.sh` creates one.

## License

[MIT](LICENSE)
