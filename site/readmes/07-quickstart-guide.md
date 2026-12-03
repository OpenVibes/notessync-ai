<div align="center">

# NotesSync AI

**Self-hosted, offline-first Notion-style notes with hybrid search, local AI, and built-in MCP — up and running in 10 minutes.**

[![Release v0.1.0](https://img.shields.io/badge/release-v0.1.0-blue)](https://github.com/OpenVibes/notessync-ai/releases/tag/v0.1.0)
[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)](LICENSE)
[![macOS 14+ Apple Silicon](https://img.shields.io/badge/macOS-14%2B%20Apple%20Silicon-black?logo=apple)](apps/macos/README.md)
[![Android 10+](https://img.shields.io/badge/Android-10%2B-3DDC84?logo=android&logoColor=white)](apps/android/)
[![Server: FastAPI + pgvector + Ollama](https://img.shields.io/badge/server-FastAPI%20%C2%B7%20pgvector%20%C2%B7%20Ollama-009688)](server/README.md)
[![MCP: 14 tools](https://img.shields.io/badge/MCP-14%20tools%20%40%20%2Fmcp-6f42c1)](docs/MCP.md)

[Pre-Flight Checklist](#before-you-start) · [10-Minute Setup](#10-minute-setup) · [Building from Source](#building-from-source-optional) · [Troubleshooting](#troubleshooting) · [FAQ](#faq)

</div>

---

NotesSync AI gives you nested pages, a Markdown block editor, instant local search, and push-then-pull sync across macOS and Android — backed by your own PostgreSQL + pgvector server and local [Ollama](https://ollama.com) models. AI agents like Claude Code and Claude Desktop can search, read, and edit your notes over the built-in `/mcp` endpoint, and every edit syncs back to your devices automatically.

<p align="center">
  <img src="docs/images/mac-page.png" alt="NotesSync AI macOS editor showing the sidebar page tree, nested blocks, checkboxes, callouts, and sync status" width="820">
</p>

### What you're setting up

```mermaid
flowchart LR
  Mac["macOS App<br/>SwiftUI · SQLite FTS5"] -- "HTTP /api/v1" --> Server["Sync Server (:8800)<br/>FastAPI · Merge3 · RRF"]
  Android["Android App<br/>Compose · Room FTS4 · WorkManager"] -- "HTTP /api/v1" --> Server
  AI["Claude Code / Desktop"] -- "Streamable HTTP /mcp<br/>(nsk_ token)" --> Server
  Server --> DB[("PostgreSQL 17<br/>pgvector · pg_trgm")]
  Server --> Ollama["Ollama (:11434)<br/>bge-m3 · qwen2.5:7b"]
```

---

## Before You Start

Check off what you need before starting the timer (~10 minutes total, mostly waiting for model pulls and the Docker build):

- [ ] **A server host** (Linux or macOS machine, always on or on your [Tailscale](https://tailscale.com) tailnet) with:
  - [ ] **Docker** with **Docker Compose**
  - [ ] **[Ollama](https://ollama.com)** installed and running
  - [ ] `git`, `curl`, and `openssl`
- [ ] **At least one client**:
  - [ ] **Mac**: macOS 14+ on Apple Silicon ([download `.dmg`](https://github.com/OpenVibes/notessync-ai/releases/tag/v0.1.0))
  - [ ] **Android**: Android 10+ phone or tablet ([download `.apk`](https://github.com/OpenVibes/notessync-ai/releases/tag/v0.1.0))
  - [ ] *(Optional)* **Claude Code** or **Claude Desktop** for MCP access
- [ ] *(Recommended for syncing away from home)* **Tailscale** installed on your server and devices so you can use a private hostname like `http://my-server:8800` without exposing port `8800` to the internet.

---

## 10-Minute Setup

### Step 1: Pull the local AI models (~3 min)

NotesSync AI uses `bge-m3` (1024-dim embeddings for hybrid search and related pages) and `qwen2.5:7b` (for Ask AI citations and inline rewrite actions).

- [ ] Make sure Ollama is running on your server host (`ollama serve` if it isn't already running as a background service)
- [ ] Pull both models:

```bash
ollama pull bge-m3
ollama pull qwen2.5:7b
```

- [ ] Confirm both models appear in your local Ollama library:

```bash
ollama list
```

**Expected output:**
`ollama list` shows both `bge-m3` and `qwen2.5:7b` under `NAME` (for example `bge-m3:latest` and `qwen2.5:7b:latest`), and `curl -s http://localhost:11434/api/tags` returns JSON listing both model names.

---

### Step 2: Configure and start the sync server (~3 min)

- [ ] Clone the repository on your server host:

```bash
git clone https://github.com/OpenVibes/notessync-ai.git
cd notessync-ai
```

- [ ] Copy the example environment file, build, and start PostgreSQL (`pgvector/pgvector:pg17`) + the FastAPI server:

```bash
cd server && cp .env.example .env && docker compose up -d --build
```

> [!IMPORTANT]
> Before keeping real notes on the server, replace the placeholder secrets in `server/.env` and re-apply with `docker compose up -d`:
> 1. Generate a JWT secret with `openssl rand -hex 32` and paste it into `JWT_SECRET`.
> 2. Set a strong random `POSTGRES_PASSWORD`.
> 3. **Update the matching password inside `DATABASE_URL`** in `server/.env` (keeping the existing host and port `5433`) so the API container can authenticate to Postgres.
>
> Leave `ALLOW_REGISTRATION=false`: the server automatically lets you register the **first** account, then locks public registration afterward.

- [ ] Check that the API, database migrations, and Ollama connection are all healthy:

```bash
curl http://localhost:8800/api/v1/health
```

**Expected output:**

```json
{"status":"ok","version":"0.1.0","db":true,"ollama":true,"index_pending":0}
```

- `"db": true` confirms PostgreSQL 17 (`pgvector`, `pg_trgm`, `unaccent`) and Alembic migrations started cleanly.
- `"ollama": true` confirms the API container reached Ollama on port `11434`.

*(Optional)* Tail server logs anytime with `cd server && docker compose logs -f api`.

---

### Step 3: Install the apps and create your account (~2 min)

Download the installers for **v0.1.0** from **[GitHub Releases](https://github.com/OpenVibes/notessync-ai/releases/tag/v0.1.0)**.

#### macOS (macOS 14+, Apple Silicon)

- [ ] Download `NotesSync-AI-0.1.0.dmg` from [Release v0.1.0](https://github.com/OpenVibes/notessync-ai/releases/tag/v0.1.0).
- [ ] Open the `.dmg` and drag **NotesSync AI** into **Applications**.
- [ ] **First launch only**: right-click **NotesSync AI** in Applications and choose **Open** (the build is ad-hoc signed, not notarized — see [macOS Gatekeeper](#macos-gatekeeper-blocks-the-app) if blocked).
- [ ] Fill in the login sheet:
  - **Server**: `http://my-server:8800` *(your server's Tailscale hostname or local address)*
  - **Username**: `3–32` lowercase characters (`[a-z0-9_.-]`)
  - **Password**: `8+` characters
- [ ] Click **Create account** on your first device (or **Log in** if you already created the account elsewhere).

**Expected result:**
The login sheet closes, the sidebar opens with your workspace, and the sync indicator at the bottom left updates to **Synced** (or **Saved**). Your credentials are stored in the macOS login Keychain and notes are cached locally in SQLite.

#### Android (Android 10+)

- [ ] Download `NotesSync-AI-0.1.0.apk` from [Release v0.1.0](https://github.com/OpenVibes/notessync-ai/releases/tag/v0.1.0) on your Android device.
- [ ] Tap the `.apk` to install it and enable **Allow from this source** when Android prompts about unknown apps (see [Android unknown sources](#android-refuses-to-install-the-apk-unknown-sources)).
- [ ] On the login screen, select **Create account** (first device) or **Sign in** (additional devices).
- [ ] Enter **Server URL** (`http://my-server:8800`), **Username**, and **Password**, then tap the submit button.

**Expected result:**
The app opens the **Home** screen and pulls your pages. Tokens are encrypted with Android Keystore (`AES/GCM/NoPadding`), notes are stored locally in Room (`notessync.db`), and WorkManager schedules background sync every 15 minutes (alongside ~2 s debounced edit sync and 60 s foreground polling).

> [!TIP]
> **Adding a second user?** Because `ALLOW_REGISTRATION=false` closes open registration once the first user exists, either sign in with your same account across devices, or run the server CLI from `server/`:
> ```bash
> docker compose exec api python -m app.cli create-user <username>
> ```

---

### Step 4: Connect an AI client via MCP (~2 min, optional)

The sync server hosts a **Streamable HTTP** MCP server at `/mcp` with **14 tools** authenticated by personal API tokens (`nsk_...`). Every page created or edited by an AI records a revision (`source = "mcp"`), re-indexes in ~2 seconds, and syncs to your Mac and phone.

#### Option A: One-click setup from the macOS app (Claude Code)

- [ ] Open **Settings** (`⌘,`) → **AI access**.
- [ ] Enter a token name (e.g. `Claude on Mac`) and click **Create token**.
- [ ] Copy the `nsk_...` token if you also want it elsewhere (it is shown only once).
- [ ] Click **Connect Claude Code on this Mac**.

**Expected output:**
A connection sheet runs `claude mcp add --scope user --transport http notessync ...` (replacing any existing `notessync` entry) without putting your token in shell history and displays:

```text
Using /path/to/claude
$ claude mcp add --scope user --transport http notessync http://my-server:8800/mcp --header "Authorization: Bearer <token>"
Done. Start a new Claude Code session and run /mcp to see the notessync tools.
```

#### Option B: CLI setup (Claude Code on Linux/macOS or token from Android)

- [ ] Create a token in either app (**Settings → AI access**) or from the server CLI inside `server/`:

```bash
docker compose exec api python -m app.cli create-token <username> "Claude Code"
```

**Expected output:**

```text
Created token 'Claude Code' (id=3b9e...) for '<username>'.
Token (shown once): nsk_...
```

- [ ] Add the server to Claude Code (replace `my-server` and `nsk_...` with your values):

```bash
claude mcp add --transport http notessync http://my-server:8800/mcp --header "Authorization: Bearer nsk_..."
```

- [ ] Start a new Claude Code session and run `/mcp`.

**Expected output:**
`notessync` shows as connected with 14 tools available. Try asking: *"List my pages in NotesSync and summarize my getting started notes."*

<details>
<summary><strong>Option C: Connect Claude Desktop (via <code>mcp-remote</code>)</strong></summary>

Add this entry to your `claude_desktop_config.json` and restart Claude Desktop:
- **macOS**: `~/Library/Application Support/Claude/claude_desktop_config.json`
- **Linux**: `~/.config/Claude/claude_desktop_config.json`
- **Windows**: `%APPDATA%\Claude\claude_desktop_config.json`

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

`--allow-http` is required by `mcp-remote` when connecting to non-`localhost` plain HTTP URLs inside a private Tailscale network. You can also copy a ready-made config snippet directly from **Settings → AI access** on macOS.

</details>

<details>
<summary><strong>Reference: All 14 built-in MCP tools</strong></summary>

| Tool | Purpose |
|---|---|
| `list_pages` | List direct children of a page (or top-level pages) |
| `get_page_tree` | Get an indented outline of the page hierarchy with IDs |
| `search_notes` | Run `hybrid`, `keyword`, or `semantic` search across notes |
| `read_page` | Read metadata, child list, and full Markdown content |
| `create_page` | Create a new page (with optional emoji `icon` and `parent_id`) |
| `update_page` | Replace `title`, `content`, `icon`, or `is_favorite` (supports `expected_rev`) |
| `edit_page` | Apply atomic exact find-and-replace edits cleanly |
| `append_to_page` | Append Markdown to the end of a page or under a specific heading |
| `move_page` | Reparent or reorder a page in the tree (rejects cycles) |
| `delete_page` | Move a page to Trash (or permanently purge with `permanent=true`) |
| `restore_page` | Restore a trashed page |
| `list_recent` | List recently updated active pages |
| `find_related` | Find semantically similar pages via `pgvector` embeddings |
| `ask_notes` | Get a server-side RAG answer grounded in your notes with `[n]` citations |

</details>

---

### Step 5: Verify everything works (2-minute tour)

Run through these four quick checks to confirm editing, search, AI, and sync are all working end to end:

- [ ] **Write with Markdown blocks**: Create a page (`⌘N` on macOS, `+` on Android), pick an emoji icon, and test Markdown shortcuts (`# `, `- `, `1. `, `[] `, `> `, ```` ``` ````, `---`) or type `/` at the start of a block for the command menu. Inline formatting works via shortcuts (`⌘B` bold, `⌘I` italic, `⌘E` code, `⇧⌘X` strike, `⌘K` link on macOS) or Markdown syntax.
- [ ] **Search online & offline (`⌘K`)**: Open the quick switcher (`⌘K` on macOS, **Search** on Android). Online, the server runs hybrid search (PostgreSQL full-text + `pg_trgm` fuzzy title match + `bge-m3` semantic vectors merged with reciprocal rank fusion). Offline, the apps automatically fall back to local full-text search (SQLite FTS5 on macOS, Room FTS4 on Android).
- [ ] **Ask AI & rewrite**: Open **Ask AI** (`⌥⌘I` on macOS, sparkles icon on Android), ask a question scoped to **This page** or **All notes**, and click a numbered `[1]` citation to jump straight to the source page. You can also run AI actions (`summarize`, `improve`, `fix_grammar`, `shorter`, `longer`, `continue`, `action_items`, `explain`, `translate`, `custom`) from the sparkles menu or `/` menu.
- [ ] **Test sync & Trash**: Edit a note on one device and wait ~2 seconds (or click the sync status / press `⌘R` on macOS) to watch it appear on your other device. Delete a test page and check **Trash** to verify **Restore** and **Delete forever**.

<table>
  <tr>
    <td align="center" width="33%">
      <img src="docs/images/mac-switcher.png" alt="Cmd+K quick switcher modal" width="260"><br>
      <sub><b>Quick Switcher (⌘K)</b> — instant local + hybrid server search</sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/images/mac-ai.png" alt="Ask AI panel with cited sources and Related pages" width="260"><br>
      <sub><b>Ask AI (⌥⌘I)</b> — cited answers via <code>qwen2.5:7b</code> + Related pages</sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/images/mac-trash.png" alt="Trash view with Restore and Delete forever buttons" width="260"><br>
      <sub><b>Trash</b> — restore pages (and sub-pages) or purge permanently</sub>
    </td>
  </tr>
</table>

---

## Building from Source (Optional)

Prefer to compile locally or run the test suites instead of using the v0.1.0 release binaries?

| Component | Requirements | Build & Test Commands | Output |
|---|---|---|---|
| **Server** | Docker + Compose | `cd server && docker compose up -d --build`<br>`cd server && docker compose exec api python -m pytest` | FastAPI + Postgres containers on port `8800` (DB localhost-only on `5433`) |
| **macOS** | macOS 14+, Swift 6 toolchain (Xcode or CLT), Pillow (first icon build only) | `cd apps/macos && swift test`<br>`./apps/macos/build.sh` | `apps/macos/dist/NotesSync AI.app`<br>`apps/macos/dist/NotesSync-AI-0.1.0.dmg` |
| **Android** | JDK 21, Android SDK (platform 35, build-tools 36) | `./apps/android/build.sh test`<br>`./apps/android/build.sh debug`<br>`./apps/android/build.sh release` | `app-debug.apk` or<br>`apps/android/dist/NotesSync-AI-0.1.0.apk` |

<details>
<summary><strong>Note on Android release signing</strong></summary>

Release APKs read signing keys from `apps/android/keystore/keystore.properties` (`storeFile`, `storePassword`, `keyAlias`, `keyPassword`), which is intentionally excluded from git. Generate a signing key once with:

```bash
cd apps/android && ./make-key.sh
```

Keep a backup of `apps/android/keystore/` — future Android updates must be signed with the same key to install over existing installs.

</details>

---

## Troubleshooting

### Ollama is not running (`"ollama": false` or `503 ai_unavailable`)

**Symptom:** `/api/v1/health` reports `"ollama": false`, the app shows *"AI needs a connection"* or `503 ai_unavailable` when using Ask AI / AI actions, or search returns only keyword matches.

**Why:** The server falls back gracefully to PostgreSQL `keyword` search when embeddings are unreachable, while Ask AI, AI rewrite actions, and Related pages require a live Ollama instance.

**Fix:**
1. Start Ollama on the server host (`ollama serve`, or launch the Ollama desktop app) and verify it responds:
   ```bash
   curl http://localhost:11434/api/tags
   ```
2. Make sure both models are downloaded (`ollama pull bge-m3` and `ollama pull qwen2.5:7b`).
3. Confirm `OLLAMA_URL` in `server/.env` points to your local Ollama port (`11434` by default — because the `api` service uses `network_mode: host`, localhost inside the container reaches Ollama on the host directly).
4. Re-run `curl http://localhost:8800/api/v1/health` and confirm `"ollama": true`.
5. If you saved notes while Ollama was stopped and want to re-embed everything immediately, run:
   ```bash
   cd server && docker compose exec api python -m app.cli reindex --all
   ```

---

### Cleartext HTTP, Tailscale, or connection refused on `http://my-server:8800`

**Symptom:** macOS says *"Can't reach `http://my-server:8800`"*, Android reports a connection error, or `mcp-remote` in Claude Desktop rejects plain HTTP.

**Why:** NotesSync AI speaks plain HTTP inside a private network (like [Tailscale](https://tailscale.com) or your LAN) instead of exposing port `8800` to the public internet. Both native apps already allow cleartext HTTP (`NSAllowsArbitraryLoads` on macOS; `cleartextTrafficPermitted="true"` in `network_security_config.xml` on Android).

**Fix:**
1. Verify Tailscale (or your local Wi-Fi/LAN) is connected on **both** the server and the client device.
2. Include `http://` and port `:8800` in the server URL (e.g. `http://my-server:8800`, not `https://` unless you terminated TLS yourself with something like `tailscale serve`).
3. Open `http://my-server:8800/api/v1/health` in a browser on the client device to rule out host firewalls blocking TCP port `8800`.
4. **Claude Desktop users:** `mcp-remote` blocks non-`localhost` `http://` URLs by default — make sure `"--allow-http"` is included in your `claude_desktop_config.json` `args`.

---

### macOS Gatekeeper blocks the app

**Symptom:** macOS refuses to open **NotesSync AI** on first launch because it is from an unidentified developer / not notarized.

**Fix:**
- **GUI:** Open **Applications**, **right-click** (or Control-click) **NotesSync AI**, choose **Open**, and click **Open** in the confirmation dialog.
- **Terminal:** Remove the quarantine attribute:
  ```bash
  xattr -dr com.apple.quarantine "/Applications/NotesSync AI.app"
  ```

> [!NOTE]
> The macOS release is ad-hoc signed. If you rebuild from source and replace `/Applications/NotesSync AI.app`, macOS may ask once for Keychain access because the Keychain item is tied to the app signature.

---

### Android refuses to install the APK (unknown sources)

**Symptom:** Tapping `NotesSync-AI-0.1.0.apk` shows a security warning and blocks installation.

**Fix:**
1. Requires **Android 10 (API 29) or later**.
2. Tap **Settings** on the installation prompt and toggle **Allow from this source** for the browser or file manager you used to open the APK, then return and tap **Install**.

---

### Registration fails with `403 registration_closed`

**Symptom:** Clicking **Create account** returns `registration_closed`.

**Fix:** Open registration is enabled automatically only until the first user exists.
- If you are setting up a **second device**, switch to **Log in** / **Sign in** with your existing credentials.
- If you want to add **another user**, run from `server/`:
  ```bash
  docker compose exec api python -m app.cli create-user <username>
  ```
  Or set `ALLOW_REGISTRATION=true` in `server/.env` and restart with `docker compose up -d`.

---

### `docker compose up` fails or the API cannot reach PostgreSQL

**Fix:** Check `server/.env`:
1. Ensure `POSTGRES_PASSWORD` is set (Compose rejects empty passwords).
2. Ensure the password inside `DATABASE_URL` matches `POSTGRES_PASSWORD` (Postgres is bound to localhost port `5433` only).
3. Inspect startup logs with `cd server && docker compose logs -f api`.

---

## FAQ

<details>
<summary><strong>Does NotesSync AI work completely offline?</strong></summary>

Yes. After your first login, both apps store every note locally (SQLite + FTS5 on macOS; Room + FTS4 on Android) and autosave every edit immediately. Offline, you can read, write, reorder, favorite, trash/restore, and run local full-text search. When connectivity returns, push-then-pull sync catches up automatically. Only Ask AI, AI rewrite actions, Related pages, and semantic/hybrid search require the server.

</details>

<details>
<summary><strong>What happens if I edit the same note offline on Mac and Android at the same time?</strong></summary>

Sync is push-then-pull. The server performs a line-by-line three-way merge (`merge3`) using the revision each device last synced (`base_rev`). Edits to different fields or different lines merge cleanly. If both devices modified the same lines, the server keeps its current content and creates a **`<title> (conflict copy)`** page right next to the original with a **Conflict** badge so no text is ever lost.

</details>

<details>
<summary><strong>Can I use different Ollama models instead of <code>bge-m3</code> and <code>qwen2.5:7b</code>?</strong></summary>

Yes — set `EMBED_MODEL` and `LLM_MODEL` in `server/.env`, pull them with `ollama pull`, and restart the `api` container. Keep in mind that the `pgvector` column (`Vector(1024)`) and `EMBED_DIM` default to `1024` dimensions (matching `bge-m3`), so any custom embedding model must also output 1024-dimensional vectors.

</details>

<details>
<summary><strong>How do I back up and restore my notes?</strong></summary>

All server notes, revision histories, and embeddings live in the `notessync_pgdata` Docker volume. Run `pg_dump` from `server/` to create a compressed backup:

```bash
cd server
docker compose exec -T db sh -c 'pg_dump -U "$POSTGRES_USER" -d "$POSTGRES_DB" -Fc' > notessync_backup.dump
```

See [`server/README.md`](server/README.md) for the matching `pg_restore` command and full configuration reference.

</details>

<details>
<summary><strong>Where can I read the full API, sync, and Markdown specs?</strong></summary>

- [`docs/CONTRACT.md`](docs/CONTRACT.md) — single source of truth for REST endpoints, sync algorithm, conflict handling, Markdown subset, and search/AI contracts
- [`server/README.md`](server/README.md) — environment variables, admin CLI, backups, and pytest suite
- [`docs/MCP.md`](docs/MCP.md) — full MCP tool schemas and JSON call examples
- [`apps/macos/README.md`](apps/macos/README.md) — keyboard shortcuts, local database path, and macOS architecture

</details>

---

## License

Released under the [MIT License](LICENSE).
