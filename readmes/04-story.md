<div align="center">

# NotesSync AI

**Your notes shouldn't be stranded across apps you don't control—or invisible to the AI tools you already use.**

A self-hosted, offline-first, Notion-style workspace for macOS and Android with hybrid semantic search, private local AI, and a built-in MCP server.

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![Release: v0.1.0](https://img.shields.io/badge/Release-v0.1.0-brightgreen.svg)](https://github.com/OpenVibes/notessync-ai/releases/tag/v0.1.0)
[![Platforms](https://img.shields.io/badge/Platforms-macOS%2014%2B%20%7C%20Android%2010%2B%20%7C%20Self--Hosted-475569.svg)](#getting-started)
[![Stack](https://img.shields.io/badge/Stack-FastAPI%20%C2%B7%20pgvector%20%C2%B7%20Ollama%20%C2%B7%20SwiftUI%20%C2%B7%20Compose%20%C2%B7%20MCP-blueviolet.svg)](#how-it-fits-together)

[The Problem](#the-problem) · [How NotesSync AI Answers It](#how-notessync-ai-answers-it) · [A Day with NotesSync AI](#a-day-with-notessync-ai) · [Getting Started](#getting-started)

</div>

---

## The Problem

Most note-taking setups break down in the same three places:

1. **Your notes are scattered.** Quick ideas sit in a phone scratchpad, project plans live in a web workspace, and meeting checklists end up in loose files that never quite stay in sync.
2. **Your workspace is rented.** Cloud note apps lock your formatting into proprietary formats and put someone else's servers between you and your own thinking. When the Wi-Fi drops on a train or a flight, even reading—let alone editing—slows to a crawl.
3. **Your AI tools can't see your notes.** Coding agents and desktop assistants can read your repositories and run tools across your machine, yet your actual context—project decisions, reading lists, rough drafts, and action items—remains stranded behind browser tabs. You end up playing human clipboard, copying Markdown back and forth just to ask a question or clean up a page.

---

## How NotesSync AI Answers It

NotesSync AI brings your notes back onto hardware you own—without giving up a calm writing experience, instant offline access, or AI assistance:

- **Offline-first native apps** on **macOS** (SwiftUI + AppKit with SQLite FTS5) and **Android** (Kotlin + Jetpack Compose with Room FTS4) store every page locally so writing and searching work whether you have signal or not.
- **A self-hosted sync server** (`server/`) built on **FastAPI**, **PostgreSQL 17**, and **pgvector** handles push-then-pull sync, line-by-line three-way merges, and non-destructive conflict copies.
- **Local AI via [Ollama](https://ollama.com)** powers hybrid keyword + semantic search (`bge-m3`), grounded Q&A with citations (`qwen2.5:7b`), and inline rewrite actions—all without sending your notes to a third-party AI cloud.
- **A built-in MCP server at `/mcp`** gives **Claude Code**, **Claude Desktop**, and any other MCP client 14 structured tools to search, read, create, edit, and organize pages directly—syncing every AI edit back to your Mac and phone automatically.

Everything across the server, macOS app, Android app, and MCP endpoint follows one shared specification in [`docs/CONTRACT.md`](docs/CONTRACT.md).

---

## A Day with NotesSync AI

### Morning at the desk — Writing on the Mac

You sit down with coffee and open **NotesSync AI** on your Mac. No browser tab, no Electron wrapper—just a native macOS 14+ app built with SwiftUI and AppKit, with Favorites pinned at the top and a nested page tree on the left that you can drag to reorder or tuck inside another page.

Writing feels effortless. Type `# ` for a heading, `- ` for bullets, `1. ` for numbered steps, `[] ` for a to-do checkbox, `> ` for a quote, ```` ``` ```` for a fenced code block, or `---` for a divider. Hit `/` on a fresh line to drop in GitHub-style callouts (`[!NOTE]`, `[!TIP]`, `[!IMPORTANT]`, `[!WARNING]`, `[!CAUTION]`) or invoke AI actions without leaving the keyboard. Inline formatting (`⌘B`, `⌘I`, `⌘E`, `⇧⌘X`, `⌘K` for web or `page://` links) styles in place and gently fades out the raw Markdown syntax until your cursor touches it.

Every keystroke saves immediately to your local SQLite database and quietly syncs to your server about two seconds after you pause.

<p align="center">
  <img src="docs/images/mac-page.png" alt="NotesSync AI on macOS showing the sidebar page tree, Favorites, block editor with tasks, quote, callout, conflict badge, and sync status bar" width="860">
</p>

Mid-sentence, you remember a related decision buried somewhere in last week's project notes. Press `⌘K` and the quick switcher appears instantly—searching local **SQLite FTS5** right away and layering in the server's **hybrid search** (PostgreSQL `tsvector` + `unaccent`, `pg_trgm` fuzzy title matching, and `bge-m3` embeddings merged with reciprocal rank fusion) as soon as the response lands.

<p align="center">
  <img src="docs/images/mac-switcher.png" alt="NotesSync AI Cmd+K quick switcher modal showing recent pages with icons and parent breadcrumbs" width="860">
</p>

Before your morning sync, you want a quick check across your workspace: *What tasks are still open?* Press `⌥⌘I` to open the **Ask AI** panel, switch between **This page** and **All notes**, and ask in plain English. Because the server splits notes into Markdown-aware chunks along headings (never cutting a fenced code block in half), `qwen2.5:7b` answers strictly from your own notes with clickable `[1]`, `[2]` citations and source previews—plus a **Related pages** list at the bottom. Need to tighten a rough paragraph or pull out action items? Open the sparkles menu in the toolbar to summarize, improve, fix grammar, make shorter or longer, continue writing, translate, or run a custom instruction, then **Insert below** or **Replace**.

<p align="center">
  <img src="docs/images/mac-ai.png" alt="NotesSync AI Ask AI panel showing cited answers from qwen2.5:7b with clickable sources, Insert into page button, Related pages, and clear offline indicator" width="860">
</p>

---

### Afternoon on the move — Offline on Android

After lunch you head out—into a subway tunnel, onto a flight, or somewhere with spotty reception. Your notes don't miss a beat.

On **Android 10+**, the Kotlin + Jetpack Compose app carries your full workspace locally in **Room**, with **FTS4** full-text search and AES-GCM **Android Keystore**-backed encryption for your session tokens. You capture new sub-pages on the train (clients generate UUID v4 IDs locally, so creating nested pages offline works seamlessly), check off errands, and search your archive without waiting on a spinner. When you're offline, Ask AI lets you know plainly that it needs a connection instead of failing mysteriously.

As soon as your phone regains connectivity, **WorkManager** (alongside foreground polling, edit debouncing, and network observers, plus a 15-minute periodic background sync) runs push-then-pull sync against your server.

> **What happens if you edited the same note on your Mac and your phone while offline?**
>
> The server keeps full `page_revisions` history and runs a line-by-line **three-way merge** (`merge3`). Edits to different sections merge cleanly on their own. If both devices changed the very same lines, nothing gets silently overwritten: the server preserves its copy, writes your device's version into a `<title> (conflict copy)` page right beside the original, and marks it with a **Conflict** badge so you can review both versions safely.

And if you clear out old scratch pages during the day, nothing disappears irrevocably—deleted pages and their sub-page trees wait in **Trash** until you click **Restore** or **Delete forever**.

<p align="center">
  <img src="docs/images/mac-trash.png" alt="NotesSync AI Trash view showing a deleted page with Restore, Delete forever, and Empty Trash controls" width="860">
</p>

---

### Evening cleanup — Ask Claude to tidy your notes via MCP

At the end of the day, your workspace holds fresh meeting notes, a few unchecked action items, and an outdated draft you forgot to file. Instead of clicking through folders yourself, let your AI assistant handle the housekeeping.

Open **Settings → AI access** on macOS or Android to mint a revocable personal API token (`nsk_...`). On macOS, one click on **Connect Claude Code on this Mac** registers the server for you—or you can run one command in your terminal:

```bash
claude mcp add --transport http notessync http://my-server:8800/mcp --header "Authorization: Bearer nsk_..."
```

*(Using Claude Desktop instead? [`docs/MCP.md`](docs/MCP.md) covers `claude_desktop_config.json` setup with `mcp-remote`.)*

Now ask Claude something natural:

> *"Look at my recent meeting notes, gather the remaining open tasks into my Roadmap checklist, and move the old scratch draft to Trash."*

Claude connects directly to NotesSync AI's built-in `/mcp` endpoint over Streamable HTTP and works through the exact same page service your apps use—calling `list_recent`, `read_page`, `edit_page` (atomic find-and-replace with optional `expected_rev` conflict checks), `append_to_page`, or `delete_page`. Every change logs a `page_revisions` entry (`source = "mcp"`), increments `seq`, queues background re-indexing (~2 seconds later), and syncs down to both your Mac and Android phone automatically.

---

## How It Fits Together

```mermaid
flowchart LR
  Mac["macOS App\nSwiftUI · SQLite + FTS5"] <-->|"HTTP /api/v1\nPush & Pull Sync"| Server["NotesSync Server\nFastAPI · Port 8800"]
  Android["Android App\nCompose · Room + FTS4"] <-->|"HTTP /api/v1\nPush & Pull Sync"| Server
  MCP["Claude Code / Claude Desktop\n14 Tools · Bearer nsk_..."] <-->|"Streamable HTTP\n/mcp"| Server
  Server <--> DB["PostgreSQL 17\npgvector · tsvector · pg_trgm"]
  Server <--> Ollama["Ollama\nbge-m3 · qwen2.5:7b"]
```

<details>
<summary><strong>Explore the 14 built-in MCP tools and shared architecture details</strong></summary>

| Category | MCP Tools |
|---|---|
| **Browse & Search** | `list_pages`, `get_page_tree`, `list_recent`, `search_notes`, `find_related`, `ask_notes` |
| **Read & Write** | `read_page`, `create_page`, `update_page`, `edit_page`, `append_to_page` |
| **Organize** | `move_page`, `delete_page`, `restore_page` |

- **Markdown subset (`docs/CONTRACT.md` §3):** Headings (`#`–`###`), paragraphs, nested bullet/numbered/to-do lists, quotes, GitHub callouts (`[!NOTE]`–`[!CAUTION]`), fenced code blocks, dividers, URL images, pipe tables (raw text), inline styling, and internal `page://<id>` links—verified byte-for-byte against `docs/fixtures/markdown/`.
- **Markdown-aware chunking:** Pages split at heading boundaries into ~1,200-character chunks (hard max 2,000, ~150 overlap) without ever splitting inside a fenced code block.
- **Sync & auth:** Client-generated UUID v4 IDs, push batches up to 100 changes, paginated pulls up to 500 changes per request, Argon2id password hashing, 1-hour access JWTs with 90-day rotating refresh tokens, and hashed `nsk_` personal API tokens.

</details>

---

## Getting Started

### 1. Start the server and local AI models

**Requirements:** Docker with Compose, and [Ollama](https://ollama.com) running on the host machine.

Pull the embedding and chat models:

```bash
ollama pull bge-m3
ollama pull qwen2.5:7b
```

Configure and launch PostgreSQL 17 (`pgvector`) and the FastAPI server:

```bash
cd server && cp .env.example .env && docker compose up -d --build
```

Before starting (or right after editing `server/.env`), set strong values for `POSTGRES_PASSWORD` and `JWT_SECRET` (for example with `openssl rand -hex 32`). Verify the server is healthy on port `8800`:

```bash
curl http://my-server:8800/api/v1/health
```

> [!NOTE]
> **Private-network first:** PostgreSQL is bound to localhost port `5433` only, and registration closes automatically after the first account is created unless `ALLOW_REGISTRATION=true`. Because the apps talk plain HTTP, run the server inside a private network such as [Tailscale](https://tailscale.com) rather than exposing port `8800` to the public internet. See [`server/README.md`](server/README.md) for the admin CLI (`create-user`, `create-token`, `reindex`) and `pg_dump` backups.

---

### 2. Install the macOS and Android apps

Prebuilt binaries are available on the **[v0.1.0 Release](https://github.com/OpenVibes/notessync-ai/releases/tag/v0.1.0)**:

- **macOS (macOS 14+ on Apple silicon):** Download `NotesSync-AI-0.1.0.dmg` and drag **NotesSync AI** to Applications. Because the build is ad-hoc signed and not notarized, right-click the app and choose **Open** the first time you launch it.
- **Android (Android 10+):** Download `NotesSync-AI-0.1.0.apk`, open it on your device, and allow installing from that source.

On first launch, enter your server URL (such as `http://my-server:8800`), create your first account or log in, and your local workspace is ready—online or off.

---

### 3. Connect Claude Code (or any MCP client)

1. Open **Settings → AI access** in either app (or run `docker compose exec api python -m app.cli create-token <username> "Claude Code"` inside `server/`).
2. Create a personal API token (`nsk_...`).
3. On macOS, click **Connect Claude Code on this Mac**, or run:

```bash
claude mcp add --transport http notessync http://my-server:8800/mcp --header "Authorization: Bearer nsk_..."
```

For Claude Desktop setup and example tool payloads, see [`docs/MCP.md`](docs/MCP.md).

---

### 4. Building and testing from source

<details>
<summary><strong>Build & test commands for Server, macOS, and Android</strong></summary>

| Component | Requirements | Commands |
|---|---|---|
| **Server** | Docker with Compose | `cd server && docker compose up -d --build`<br>Tests: `cd server && docker compose exec api python -m pytest` |
| **macOS** | macOS 14+, Swift 6 toolchain (Xcode or Command Line Tools) | Tests: `cd apps/macos && swift test`<br>Package `.app` & `.dmg`: `apps/macos/build.sh` |
| **Android** | JDK 21, Android SDK (platform 35, build-tools 36) | `apps/android/build.sh test`<br>`apps/android/build.sh debug`<br>`apps/android/build.sh release` |

> Release APKs read signing details from `apps/android/keystore/keystore.properties` (`storeFile`, `storePassword`, `keyAlias`, `keyPassword`), which is not checked in; run `apps/android/make-key.sh` to create one.

</details>

---

## Documentation & License

- [`docs/CONTRACT.md`](docs/CONTRACT.md) — Shared protocol for data model, Markdown serialization, auth, push/pull sync, search, AI, and clients
- [`docs/MCP.md`](docs/MCP.md) — MCP server guide, token creation, Claude Desktop setup, and all 14 tool schemas
- [`server/README.md`](server/README.md) — Environment variables, Docker Compose setup, admin CLI, and backups
- [`apps/macos/README.md`](apps/macos/README.md) — Keyboard shortcuts, package layout, and development aids
- [`LICENSE`](LICENSE) — Released under the **MIT License**
