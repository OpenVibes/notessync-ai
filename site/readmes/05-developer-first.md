<div align="center">

# NotesSync AI

**Self-hosted, offline-first, contract-driven notes platform with three-way sync, hybrid pgvector search, local Ollama RAG, and a built-in MCP server.**

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Release: v0.1.0](https://img.shields.io/badge/release-v0.1.0-0969da.svg)](https://github.com/OpenVibes/notessync-ai/releases/tag/v0.1.0)
[![Platforms](https://img.shields.io/badge/platforms-macOS%2014%2B%20(Apple%20Silicon)%20%7C%20Android%2010%2B-lightgrey.svg)](https://github.com/OpenVibes/notessync-ai/releases/tag/v0.1.0)
[![Stack](https://img.shields.io/badge/stack-FastAPI%20%C2%B7%20PostgreSQL%2017%20%2B%20pgvector%20%C2%B7%20Ollama%20%C2%B7%20MCP-2ea44f.svg)](#architecture)

</div>

NotesSync AI consists of four components built against a single wire specification ([`docs/CONTRACT.md`](docs/CONTRACT.md)): a **FastAPI + PostgreSQL 17 (`pgvector`)** backend, a native **macOS** client (`SwiftUI` + `AppKit` + `SQLite FTS5`), a native **Android** client (`Kotlin` + `Jetpack Compose` + `Room FTS4`), and an embedded **Model Context Protocol (MCP)** server mounted at `/mcp`. Every mutation—whether pushed from an offline device or invoked by an AI agent—passes through a single transactional page service (`apply_change`), producing monotonic revision history, automatic conflict resolution, and debounced background indexing.

**Contents:** [Architecture](#architecture) · [Sync & Conflict Resolution](#sync--conflict-resolution) · [Data Model](#data-model) · [Markdown Subset](#markdown-subset) · [Search & AI Pipeline](#search--ai-pipeline) · [REST API & `curl`](#rest-api-summary) · [MCP Server](#mcp-server-mcp) · [Quickstart](#quickstart) · [Repository Layout](#repository-layout) · [Running Tests](#running-the-test-suites)

---

## Architecture

```mermaid
flowchart LR
    subgraph Clients["Offline-First Native Clients"]
        Mac["macOS App — SwiftUI + AppKit<br/>SQLite WAL + FTS5 · Keychain"]
        And["Android App — Jetpack Compose<br/>Room + FTS4 · Keystore · WorkManager"]
    end

    subgraph Agents["AI / MCP Clients"]
        MCPClient["Claude Code / Claude Desktop<br/>Streamable HTTP + Bearer nsk_..."]
    end

    subgraph Server["FastAPI + Uvicorn (port 8800)"]
        Auth["Auth Router<br/>Argon2id · HS256 JWT · Rotating Refresh"]
        SyncAPI["Sync & Pages REST<br/>/api/v1/sync/* · /api/v1/pages/*"]
        MCPSrv["FastMCP Server (/mcp)<br/>14 Tools · Stateless HTTP"]
        PageSvc["Transactional Write Gate<br/>apply_change + merge3 + page_revisions"]
        SearchAI["Search & AI Service<br/>RRF · Subtree RAG · SSE · Transform"]
        Worker["IndexWorker (asyncio)<br/>~2s Debounce · SKIP LOCKED"]
    end

    subgraph Storage["Storage & Local Inference"]
        PG["PostgreSQL 17<br/>pages · page_revisions · page_chunks<br/>TSVECTOR + pg_trgm + Vector(1024) HNSW"]
        Ollama["Ollama (port 11434)<br/>bge-m3 (1024-d) · qwen2.5:7b (LLM)"]
    end

    Mac -->|"HTTP /api/v1"| Auth
    Mac -->|"HTTP /api/v1"| SyncAPI
    Mac -->|"HTTP /api/v1"| SearchAI
    And -->|"HTTP /api/v1"| Auth
    And -->|"HTTP /api/v1"| SyncAPI
    And -->|"HTTP /api/v1"| SearchAI
    MCPClient -->|"Streamable HTTP /mcp"| MCPSrv

    SyncAPI --> PageSvc
    MCPSrv --> PageSvc
    MCPSrv --> SearchAI
    PageSvc --> PG
    SearchAI --> PG
    SearchAI -->|"Embed / Chat"| Ollama
    Worker -->|"Poll index_queue"| PG
    Worker -->|"Embed chunks"| Ollama
```

### Design Invariants

- **Single source of truth:** [`docs/CONTRACT.md`](docs/CONTRACT.md) defines JSON wire types, error envelopes, Markdown serialization rules, sync state machines, and search semantics across Python, Swift, and Kotlin.
- **Unified write path:** Both `POST /api/v1/sync/push` and MCP write tools (`create_page`, `update_page`, `edit_page`, `append_to_page`, `move_page`, `delete_page`, `restore_page`) execute through `apply_change` under a per-user PostgreSQL advisory transaction lock (`pg_advisory_xact_lock`), guaranteeing `page_revisions` snapshots (`source = app|mcp|ai|api`), `page_seq` increments, and `index_queue` upserts.
- **Private-network transport:** Clients communicate over plain HTTP (enabled via `NSAllowsArbitraryLoads` on macOS and `network_security_config.xml` on Android) intended for localhost or a private overlay such as Tailscale rather than public internet exposure.
- **Locked-down registration by default:** `ALLOW_REGISTRATION=false` permits registration only when the `users` table is empty, preventing unauthorized sign-ups once the owner's account exists.

<details>
<summary><strong>macOS Client UI Reference</strong> — block editor, Ask AI citations, Cmd+K quick switcher, and Trash</summary>

| Block Editor & Conflict Badge | Ask AI Panel & Grounded Citations |
|---|---|
| <img src="docs/images/mac-page.png" alt="macOS block editor with nested page tree, conflict badge, and sync status bar" width="460"/> | <img src="docs/images/mac-ai.png" alt="Ask AI inspector showing scoped RAG answer, numbered citations, sources, and offline notice" width="460"/> |
| **Cmd+K Quick Switcher** | **Trash & Subtree Restore** |
| <img src="docs/images/mac-switcher.png" alt="Cmd+K quick switcher modal over the editor" width="460"/> | <img src="docs/images/mac-trash.png" alt="Trash view with Restore, Delete forever, and Empty Trash actions" width="460"/> |

</details>

---

## Sync & Conflict Resolution

Sync is **push-then-pull** over full page snapshots (never partial diffs). Clients generate lowercase UUID v4 `id`s locally so pages can be created offline (`rev = 0`, `base_rev = 0`). The server is the sole authority for `rev` (per-page revision counter starting at `1`) and `seq` (a server-global monotonic `BIGINT` generated from PostgreSQL sequence `page_seq`).

### Client-Side State

| Scope | Field | Semantics |
|---|---|---|
| Per page | `base_rev` | Last server `rev` known to this client (`0` if created offline and never synced). |
| Per page | `dirty` | `true` when local edits have not yet been accepted by the server. |
| Per page | `local_version` | Monotonically incremented on every local write; guards against clearing `dirty` when an edit occurs while a push is in flight. |
| Per page | `sync_error` | Populated if the server returns `status: "rejected"` (clears `dirty` and surfaces a badge). |
| Per account | `cursor` | Highest `seq` observed from push or pull responses (initially `0`). |
| Per account | `device_id` | Stable client-generated UUID v4 persisted across sessions. |

### Push-Then-Pull Sequence (with Merge & Conflict Copy)

```mermaid
sequenceDiagram
    autonumber
    participant C as Client (macOS / Android)
    participant S as FastAPI (/api/v1/sync)
    participant DB as PostgreSQL (pages + page_revisions)

    Note over C: Dirty pages queued (local_version = v1)
    C->>+S: POST /api/v1/sync/push {device_id, changes[max 100]}
    S->>DB: pg_advisory_xact_lock(user_id) + topological parent sort

    alt New page (base_rev == 0) or Fast-forward (base_rev == server.rev)
        S->>DB: Insert/Update page (rev+1, nextval page_seq), page_revision, index_queue
        S-->>C: result.status = "applied", page
    else Client behind (0 < base_rev < server.rev)
        S->>DB: Load base snapshot from page_revisions (page_id, rev = base_rev)
        S->>S: merge_scalar_fields (changed vs base; tie-break by later updated_at)
        S->>S: merge3.Merge3 line-based 3-way merge on content
        alt Clean 3-way merge
            S->>DB: Save merged page (rev+1, next seq) + page_revision + index_queue
            S-->>C: result.status = "merged", page
        else Overlapping content edits
            S->>DB: Keep server content + merged scalars on original page
            S->>DB: Create "<title> (conflict copy)" (new UUID, rev=1, next seq, midpoint sort_order)
            S-->>C: result.status = "conflict", page + conflict_copy
        end
    else Invalid (cycle, content over 1 MB, title over 500 chars, purged target)
        S-->>C: result.status = "rejected", error = "code: detail"
    end
    S-->>-C: 200 OK {results, cursor}

    Note over C: If local_version == v1: adopt page, base_rev=page.rev, dirty=false.<br/>If edited in flight: keep local edits, dirty=true, advance base_rev=page.rev.<br/>Insert conflict_copy if present.

    loop While has_more == true
        C->>+S: GET /api/v1/sync/pull?since=cursor&limit=500
        S->>DB: SELECT pages WHERE user_id = :u AND seq > :since ORDER BY seq ASC LIMIT :limit
        S-->>-C: 200 OK {pages, cursor, has_more}
        Note over C: If purged: delete locally.<br/>Else if !dirty: overwrite & set base_rev=page.rev.<br/>Else (dirty): skip overwrite; next push merges server-side.<br/>Persist new cursor.
    end
```

### Conflict, Purge & Trigger Rules

- **Idempotent retries:** Re-pushing an identical payload returns `status: "applied"` without incrementing `rev` or `seq`. If a client's initial `base_rev = 0` creation succeeded on the server but the response was lost, a subsequent push with `base_rev = 0` is reconciled against `rev = 1`.
- **Conflict copies:** Overlapping line edits preserve the server's `content` on the original page, apply non-conflicting scalar metadata updates, and spawn a new active page titled `"<title> (conflict copy)"` under the same `parent_id` with `sort_order` placed immediately after the original. Both apps render a **Conflict** badge until the user resolves and deletes the copy.
- **Soft Trash vs. Purge Tombstones:** Trashing sets `deleted_at` (children retain `deleted_at = null` and inherit hidden status from any trashed ancestor). Setting `purged = true` permanently wipes `title`, `content`, and `icon` on the page and all descendants recursively, producing purged tombstones so offline devices delete them on their next pull.
- **Sync triggers:** On launch/login, ~2 seconds after the last edit (debounced), every 60 seconds while foregrounded, on network restoration (`NWPathMonitor` on macOS, `ConnectivityManager.NetworkCallback` on Android), on manual trigger (`⌘R` / Settings), and via Android `WorkManager` periodic sync (every 15 minutes with `NetworkType.CONNECTED` + expedited one-time retry if a debounced push fails offline).

---

## Data Model

### Wire Entity: `Page`

`Page` is the sole synced entity. All timestamps are RFC 3339 UTC with millisecond precision (`YYYY-MM-DDTHH:MM:SS.mmmZ`).

```json
{
  "id": "4f0c2a8e-8a39-4a8e-9a7e-0f6d1c2b3a4d",
  "parent_id": null,
  "title": "Project ideas",
  "icon": "💡",
  "content": "# Ideas\n\n- [ ] Ship v1\n",
  "sort_order": 1024.0,
  "is_favorite": false,
  "created_at": "2026-12-01T16:20:00.123Z",
  "updated_at": "2026-12-01T16:25:12.004Z",
  "deleted_at": null,
  "purged": false,
  "rev": 3,
  "seq": 118
}
```

| Field | Type | Constraints / Semantics |
|---|---|---|
| `id` | `uuid` | Client-generated UUID v4 (lowercase hyphenated), immutable. |
| `parent_id` | `uuid \| null` | `null` = top-level root. Ancestor cycles rejected with `cycle: ...`. |
| `title` | `string` | `0–500` chars (empty renders as `"Untitled"`). |
| `icon` | `string \| null` | Single emoji (`≤ 64` chars) or `null`. |
| `content` | `string` | Canonical §3 Markdown (`≤ 1 MB` UTF-8). Does not duplicate `title`. |
| `sort_order` | `double` | Ascending sibling order; insert midpoint `(a+b)/2`, append `last + 1024`, prepend `first - 1024`. Ties break by `created_at`, then `id`. |
| `is_favorite` | `bool` | Pins page in sidebar Favorites. |
| `created_at` | `timestamp` | Client creation timestamp. |
| `updated_at` | `timestamp` | Last modification timestamp (used as tie-breaker in scalar field merges). |
| `deleted_at` | `timestamp \| null` | Non-null = in Trash (`null` = active unless an ancestor is trashed). |
| `purged` | `bool` | Permanent tombstone (`title`/`content` cleared). Cannot be un-purged. |
| `rev` | `int` | Server revision counter (`>= 1` on server; `0` locally before first sync). |
| `seq` | `int64` | Server-global monotonic sequence (`page_seq`), updated on every accepted mutation. |

### Persistence Layers

| Layer | Engine | Schema & Indexes |
|---|---|---|
| **Server** | PostgreSQL 17 (`pgvector`, `pg_trgm`, `unaccent`) | 8 tables: `users`, `refresh_tokens` (rotation via `family_id` & `replaced_by_id`), `api_tokens` (SHA-256 hashed `nsk_` tokens), `login_rate_limits`, `pages` (`ix_pages_user_seq`, `ix_pages_user_parent`, GIN `ix_pages_title_trgm`), `page_revisions` (unique `(page_id, rev)`, stores `device_id` + `source`), `page_chunks` (`tsv` GIN + `Vector(1024)` HNSW cosine), `index_queue`. |
| **macOS** | SQLite 3 (WAL mode) | `~/Library/Application Support/NotesSync AI/notes.sqlite`: `pages` table (wire + sync state columns), `pages_fts` FTS5 virtual table (`tokenize='unicode61 remove_diacritics 2'`) maintained by `AFTER INSERT/DELETE/UPDATE` triggers, `kv` table. Tokens stored in Login Keychain (`com.openvibes.notessync`). |
| **Android** | Room (`notessync.db`) | `PageEntity` (`pages`) + `PageFtsEntity` (`@Fts4(contentEntity = PageEntity::class)` `pages_fts`). Session state & `cursor`/`device_id` stored in DataStore Preferences; tokens encrypted with AES-256-GCM via `AndroidKeystoreEncryptor`. |

---

## Markdown Subset

All three parsers and serializers (Python server chunker, Swift `NotesSyncCore`, Kotlin `:markdown` module) implement the exact subset in [`docs/CONTRACT.md`](docs/CONTRACT.md) §3 and validate byte-for-byte round-tripping against shared fixtures in [`docs/fixtures/markdown/`](docs/fixtures/markdown/).

| Block Type | Syntax | Serialization & Parser Behavior |
|---|---|---|
| Headings 1–3 | `# `, `## `, `### ` | Tracked by chunker to build `heading_path` breadcrumbs. |
| Paragraph | Plain text lines | Consecutive non-blank lines stay in one paragraph (soft breaks preserved); unsupported Markdown (`* bullets`, HTML, setext headings) passes through unchanged. |
| Bulleted list | `- ` | Nesting indented by `2` spaces per level. |
| Numbered list | `1. `, `2. ` … | Automatically renumbered `1, 2, 3…` per contiguous sibling run; child offset is `3` spaces under `1.`–`9.`, `4` spaces under `10.`–`99.`. |
| To-do list | `- [ ] ` / `- [x] ` | Nesting indented by `2` spaces per level. |
| Quote | `> ` | Every line prefixed with `> `. |
| Callout | `> [!NOTE]`, `> [!TIP]`, `> [!IMPORTANT]`, `> [!WARNING]`, `> [!CAUTION]` | GitHub alert syntax followed by `> ` body lines. |
| Fenced code | ```` ```lang ```` … ```` ``` ```` (or `~~~`) | Inner content is never parsed; preserved verbatim. |
| Divider | `---` | Standalone horizontal rule block. |
| Image | `![alt](url)` | Standalone block; rendered from URL in v0.1.0 (no binary uploads). |
| Table | GFM pipe table | Preserved and edited as raw Markdown text in v0.1.0. |

- **Inline spans:** `**bold**`, `*italic*`, `` `code` ``, `~~strike~~`, `[text](https://…)`, and internal page links `[Title](page://<page-id>)`.
- **Canonical serialization:** Blocks are separated by one blank line (`\n\n`), except adjacent list items in the same run (`\n`). A blank line between list items splits the run and is preserved via `blank_line_before` on clients. Non-empty content always ends with a single `\n`; empty pages serialize to `""`.

---

## Search & AI Pipeline

```mermaid
flowchart LR
    Write["Page Write<br/>Sync Push or MCP"] --> Queue["index_queue<br/>Upsert (page_id, enqueued_at)"]
    Queue -->|"~2s Debounce · SKIP LOCKED"| Chunker["chunk_markdown<br/>Heading Stack · 1200/2000 Chars · 150 Overlap"]
    Chunker -->|"Build embed_text"| Hash{"SHA-256 content_hash<br/>in existing chunks?"}
    Hash -->|"Hit"| Reuse["Reuse cached Vector(1024)"]
    Hash -->|"Miss"| Embed["Ollama POST /api/embed<br/>bge-m3 (1024 dims)"]
    Reuse --> Store["Insert page_chunks<br/>tsvector (A/B/C) + Vector(1024)"]
    Embed --> Store

    Query["GET /api/v1/search?q=..."] --> Lex["Keyword Branch<br/>websearch_to_tsquery + pg_trgm"]
    Query --> Sem["Semantic Branch<br/>Ollama embed_query + HNSW Cosine"]
    Lex --> RRF["Reciprocal Rank Fusion (k=60)<br/>1/(60+r_kw) + 1/(60+r_sem)"]
    Sem --> RRF
    RRF -->|"Ollama Down"| KeywordOnly["Automatic Fallback<br/>mode: keyword"]
```

### Indexing & Retrieval Details

1. **Debounced background indexing:** Every accepted page write upserts `(page_id, user_id, enqueued_at)` into `index_queue`. `IndexWorker` polls at `0.5s` intervals, claims rows older than `INDEX_DEBOUNCE_SECONDS` (`2.0s` default) using `FOR UPDATE SKIP LOCKED`, and acquires a per-page session advisory lock (`pg_try_advisory_lock`) before reading/writing so external HTTP calls to Ollama never hold DB row locks. Trashed pages, pages with trashed ancestors, and purged pages have their `page_chunks` removed.
2. **Markdown-aware chunking (`server/app/services/chunker.py`):**
   - Walks parsed §3 blocks while maintaining a `heading_path` stack (e.g., `["Architecture", "Sync"]`).
   - Joins blocks at block boundaries up to `1200` target characters (`2000` hard max) with `~150` characters of trailing context overlap from the preceding chunk.
   - Keeps fenced code blocks intact (only splitting an oversized single fence `> 2000` chars at newline boundaries, re-wrapping each fragment in its fence header/footer).
   - Builds embedding input `"<page title> > <heading path>\n\n<chunk text>"` and hashes it with SHA-256 (`content_hash`) so edits to one section only re-embed changed chunks.
3. **Hybrid scoring & RRF (`server/app/services/search.py`):**
   - **Keyword branch:** PostgreSQL `websearch_to_tsquery('simple', unaccent(:q))` scored via `ts_rank_cd` against `tsv` weights `A` (`title`), `B` (`heading_path`), and `C` (`text`), combined with `pg_trgm` title matching (`similarity >= 0.28` or `word_similarity >= 0.48` for queries `>= 3` chars) and `ts_headline` `<mark>` snippets.
   - **Semantic branch:** Embeds the query with `bge-m3` (backed by a `512`-entry LRU cache), runs `SET LOCAL hnsw.iterative_scan = 'relaxed_order'` inside the transaction so post-filtering by `user_id`/active pages stays accurate, filters cosine similarity `>= 0.25`, and ranks by `c.embedding <=> query_vector`.
   - **Fusion & fallback:** Combines top keyword and semantic candidates (deduped to best chunk per page) using Reciprocal Rank Fusion with `k = 60`. If Ollama is offline or an embedding dimension mismatch occurs, hybrid search seamlessly degrades and reports `"mode": "keyword"`. When clients are offline, macOS falls back to SQLite `FTS5` and Android falls back to Room `FTS4` (`pages_fts` with `LIKE` fallback).
4. **LLM RAG & Editing (`server/app/services/ai.py`):**
   - **`POST /api/v1/ai/ask`:** Runs hybrid retrieval (with relaxed `OR` keyword fallback if strict `AND` returns nothing; optionally scoped to `page_id` and its active subtree via recursive CTE), prompts `qwen2.5:7b` (`temperature = 0.1`, dynamic `num_ctx` up to `32768`) to answer strictly from retrieved chunks with `[1]`, `[2]` citations, and remaps `sources` to cited order. Supports SSE streaming (`?stream=true` emitting `delta`, `sources`, and `done` events).
   - **`POST /api/v1/ai/transform`:** Runs inline transformations (`summarize`, `improve`, `fix_grammar`, `shorter`, `longer`, `continue`, `action_items`, `explain`, `translate`, `custom`) with `temperature = 0.2` constrained to the §3 Markdown subset.
   - **`GET /api/v1/pages/{id}/related`:** Averages and L2-normalizes the target page's chunk embeddings (or embeds a seed excerpt if not yet indexed) to query nearest HNSW neighbors excluding the page itself.

---

## REST API Summary

All API routes except `/api/v1/health`, `/api/v1/auth/register`, `/api/v1/auth/login`, and `/api/v1/auth/refresh` require `Authorization: Bearer <access_jwt_or_nsk_token>`.

| Group | Method & Path | Purpose / Notes |
|---|---|---|
| **Health** | `GET /api/v1/health` | Unauthenticated readiness probe (`status`, `version`, `db`, `ollama`, `index_pending`). Returns `503` if DB unreachable. |
| **Auth** | `POST /api/v1/auth/register` | Creates user (Argon2id hash) + returns tokens (`201`). Open when 0 users exist or `ALLOW_REGISTRATION=true`; else `403 registration_closed`. |
| | `POST /api/v1/auth/login` | Issues 1h HS256 access JWT + 90d opaque refresh token. Rate-limited after 5 failures in 15 min (`429 rate_limited`). |
| | `POST /api/v1/auth/refresh` | Rotates refresh token (`family_id` tracking); reuse or expiry returns `401 unauthorized`. |
| | `POST /api/v1/auth/logout` | Requires Bearer access token + `refresh_token` body; revokes token family (`204`). |
| | `GET /api/v1/me` | Returns authenticated `{ "user": { "id", "username", "created_at" } }`. |
| **API Tokens** | `POST /api/v1/tokens` | Mints non-expiring `nsk_...` personal API token (`201`, plaintext shown once; stored SHA-256 hashed). |
| | `GET /api/v1/tokens` | Lists user's personal API tokens (`id`, `name`, `created_at`, `last_used_at`). |
| | `DELETE /api/v1/tokens/{id}` | Revokes a personal API token (`204`). |
| **Sync** | `POST /api/v1/sync/push` | Pushes `<= 100` full page changes; returns per-item `applied \| merged \| conflict \| rejected`, `conflict_copy`, and updated `cursor`. |
| | `GET /api/v1/sync/pull` | Query `since=<seq>&limit=500`; returns pages with `seq > since` ordered ascending, `cursor`, and `has_more`. |
| **Pages (RO)** | `GET /api/v1/pages` | Query `parent_id=<uuid\|root>&include_trash=false`; returns summaries without `content`, plus `child_count`. |
| | `GET /api/v1/pages/{id}` | Returns full `Page` object. Writes must go through sync push or `/mcp`. |
| **Search & AI** | `GET /api/v1/search` | Query `q`, `mode=hybrid\|keyword\|semantic`, `limit=20` (`1–100`), `include_trash=false`. |
| | `GET /api/v1/pages/{id}/related` | Query `limit=5` (`1–50`); semantic nearest pages (`503 ai_unavailable` if embeddings disabled/down). |
| | `POST /api/v1/ai/ask` | Body `{question, page_id?, limit=8}`; optional `?stream=true` for SSE (`delta`, `sources`, `done`). |
| | `POST /api/v1/ai/transform` | Body `{action, text, instruction?, page_id?}`; returns transformed Markdown `{result, model}`. |
| | `GET /api/v1/ai/status` | Reports `embeddings` and `llm` readiness plus indexed `pages`, `chunks`, and `pending` queue count. |
| **MCP** | `GET\|POST\|DELETE /mcp` | Streamable HTTP MCP transport authenticated with `Bearer nsk_...` (or access JWT). |

**Limits & error format:** `content <= 1 MB`, `title <= 500 chars`, push batch `<= 100`, pull limit `<= 500`, max HTTP body `110 MB` (`413 payload_too_large`). All errors return `{"error": {"code": "<slug>", "message": "<human text>"}}` using codes: `invalid_request` (400/422), `invalid_credentials` (401), `token_expired` (401), `unauthorized` (401), `forbidden` (403), `registration_closed` (403), `not_found` (404), `conflict` (409), `payload_too_large` (413), `rate_limited` (429), `ai_unavailable` (503), `internal` (500).

### `curl` Examples

```bash
# 1. Health check
curl -s http://my-server:8800/api/v1/health

# 2. Register first user (or login via /api/v1/auth/login) and capture JWT
curl -s -X POST http://my-server:8800/api/v1/auth/register \
  -H "Content-Type: application/json" \
  -d '{"username":"notes_admin","password":"correct-horse-battery-staple","device_name":"CLI"}'

# 3. Create a personal API token (nsk_...) for scripts or MCP clients
curl -s -X POST http://my-server:8800/api/v1/tokens \
  -H "Authorization: Bearer <access_jwt>" \
  -H "Content-Type: application/json" \
  -d '{"name":"CI & Claude Code"}'

# 4. Push a new page (client-generated UUID v4, base_rev = 0)
curl -s -X POST http://my-server:8800/api/v1/sync/push \
  -H "Authorization: Bearer nsk_..." \
  -H "Content-Type: application/json" \
  -d '{
    "device_id": "11111111-1111-4111-8111-111111111111",
    "changes": [{
      "id": "4f0c2a8e-8a39-4a8e-9a7e-0f6d1c2b3a4d",
      "base_rev": 0,
      "parent_id": null,
      "title": "Architecture Notes",
      "icon": "📐",
      "content": "# Sync\n\n- [x] Verify push/pull\n",
      "sort_order": 1024.0,
      "is_favorite": false,
      "created_at": "2026-12-01T16:20:00.123Z",
      "updated_at": "2026-12-01T16:20:00.123Z",
      "deleted_at": null,
      "purged": false
    }]
  }'

# 5. Pull changes since cursor 0
curl -s "http://my-server:8800/api/v1/sync/pull?since=0&limit=500" \
  -H "Authorization: Bearer nsk_..."

# 6. Hybrid search & Ask AI
curl -s "http://my-server:8800/api/v1/search?q=three-way+merge&mode=hybrid&limit=10" \
  -H "Authorization: Bearer nsk_..."

curl -s -X POST http://my-server:8800/api/v1/ai/ask \
  -H "Authorization: Bearer nsk_..." \
  -H "Content-Type: application/json" \
  -d '{"question":"How are sync conflicts resolved?","limit":8}'
```

---

## MCP Server (`/mcp`)

The server exposes 14 tools via `FastMCP` (`stateless_http=True`) at `/mcp`. Every MCP write executes `apply_change(..., source="mcp")`, recording a `page_revisions` entry, incrementing `seq`, queueing re-indexing, and syncing to all macOS and Android devices automatically.

| Tool | Arguments (`?` = optional) | Behavior |
|---|---|---|
| `list_pages` | `parent_id?` (`null`/`"root"`), `include_trash?` (`false`) | Lists direct children with `id`, `icon`, `title`, `child_count`, and `updated_at`. |
| `get_page_tree` | `root_id?`, `max_depth?` (`3`, `1–10`) | Returns indented Markdown hierarchy of active pages with UUIDs. |
| `search_notes` | `query`, `mode?` (`"hybrid"`), `limit?` (`10`, `1–50`) | Hybrid/keyword/semantic search returning `page_id`, title, `heading_path`, score, snippet. |
| `read_page` | `page_id`, `with_line_numbers?` (`false`) | Returns metadata (`rev`, `parent_id`, `updated_at`), direct children, and full Markdown body. |
| `create_page` | `title`, `content?` (`""`), `parent_id?`, `icon?` | Creates page appended to sibling list (`+1024.0`); returns `id`, `rev`, `seq`. |
| `update_page` | `page_id`, `title?`, `content?`, `icon?`, `is_favorite?`, `expected_rev?` | Replaces specified fields; rejects cleanly if `expected_rev` is stale. |
| `edit_page` | `page_id`, `edits: [{old_text, new_text}]`, `expected_rev?` | Atomically applies ordered exact replacements; fails without modifying if any `old_text` matches `0` or `>1` times. |
| `append_to_page` | `page_id`, `content`, `under_heading?` | Appends Markdown to page end or end of target heading section (respecting list boundaries). |
| `move_page` | `page_id`, `new_parent_id?` (`null`), `after_page_id?` | Reparents and/or recomputes midpoint `sort_order` after sibling; rejects ancestor cycles. |
| `delete_page` | `page_id`, `permanent?` (`false`) | Moves to Trash (`deleted_at`) or purges page + subtree (`purged = true`) when `permanent=true`. |
| `restore_page` | `page_id` | Clears `deleted_at` on a trashed non-purged page. |
| `list_recent` | `limit?` (`10`, `1–50`) | Lists most recently updated active pages (excluding descendants of trashed ancestors). |
| `find_related` | `page_id`, `limit?` (`5`, `1–20`) | Finds semantically nearest active pages via `pgvector` HNSW. |
| `ask_notes` | `question`, `page_id?` | Server-side RAG answer grounded in notes (optionally scoped to `page_id` subtree) with `[n]` citations. |

### Connecting Claude Code / Claude Desktop

In either native app, **Settings → AI access** generates `nsk_` tokens and copyable snippets (the macOS app also provides a one-click **Connect Claude Code on this Mac** button):

```bash
claude mcp add --transport http notessync http://my-server:8800/mcp --header "Authorization: Bearer nsk_..."
```

For Claude Desktop (`claude_desktop_config.json`), bridge Streamable HTTP over plain HTTP using `mcp-remote` (full instructions in [`docs/MCP.md`](docs/MCP.md)):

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

---

## Quickstart

### 1. Pull Ollama Models & Start the Server

Requires Docker with Compose and [Ollama](https://ollama.com) running on the host (the API container uses `network_mode: host` to reach Ollama on `:11434` and PostgreSQL bound to loopback port `5433`):

```bash
ollama pull bge-m3
ollama pull qwen2.5:7b
```

```bash
cd server && cp .env.example .env && docker compose up -d --build
```

Edit `server/.env` before starting to set `POSTGRES_PASSWORD`, a matching `DATABASE_URL` password, and `JWT_SECRET` (`openssl rand -hex 32`). Alembic migrations run automatically on API startup (`alembic upgrade head`).

<details>
<summary><strong>Server Admin CLI & Database Backups</strong></summary>

Run inside `server/`:

```bash
# Create user (interactive prompt or --password-stdin)
docker compose exec api python -m app.cli create-user <username> [--password-stdin]

# Create a personal API token (nsk_...) for scripts / MCP
docker compose exec api python -m app.cli create-token <username> "Claude Code"

# Re-enqueue unindexed pages (or all non-purged pages with --all)
docker compose exec api python -m app.cli reindex [--all]

# Compressed pg_dump backup & pg_restore
docker compose exec -T db sh -c 'pg_dump -U "$POSTGRES_USER" -d "$POSTGRES_DB" -Fc' > notessync_backup.dump
docker compose exec -T db sh -c 'pg_restore -U "$POSTGRES_USER" -d "$POSTGRES_DB" --clean --if-exists' < notessync_backup.dump
```

</details>

### 2. Install or Build Native Clients

Prebuilt binaries (`NotesSync-AI-0.1.0.dmg` for macOS 14+ Apple Silicon, `NotesSync-AI-0.1.0.apk` for Android 10+) are published on [GitHub Releases (`v0.1.0`)](https://github.com/OpenVibes/notessync-ai/releases/tag/v0.1.0). Note that the macOS DMG is ad-hoc signed and not notarized (right-click → **Open** on first launch).

| Platform | Requirements | Build Commands (from repo root) | Output |
|---|---|---|---|
| **macOS** | macOS 14+, Apple Silicon, Swift 6 toolchain (Xcode) | `apps/macos/build.sh` | `apps/macos/dist/NotesSync AI.app` & `NotesSync-AI-0.1.0.dmg` |
| **Android** | JDK 21, Android SDK (platform `35`, build-tools `36.0.0`) | `apps/android/build.sh debug` or `apps/android/build.sh release` | `apps/android/app/build/outputs/apk/debug/app-debug.apk` or `apps/android/dist/NotesSync-AI-0.1.0.apk` |

For signed Android release builds, run `apps/android/make-key.sh` once to generate `apps/android/keystore/release.jks` and `keystore.properties` (excluded from Git).

---

## Repository Layout

```text
.
├── docs/
│   ├── CONTRACT.md                      # Shared wire, sync, Markdown, search, AI & MCP specification
│   ├── MCP.md                           # Claude Code / Claude Desktop setup & tool payload examples
│   ├── fixtures/markdown/               # Byte-for-byte cross-platform Markdown round-trip test fixtures
│   └── images/                          # macOS app screenshots (mac-page, mac-ai, mac-switcher, mac-trash)
├── server/
│   ├── docker-compose.yml               # pgvector/pgvector:pg17 (port 5433) + host-networked FastAPI service
│   ├── Dockerfile                       # Python 3.13-slim; runs `alembic upgrade head` before Uvicorn
│   ├── alembic/versions/                # Initial schema (extensions, tables, GIN/trgm/HNSW indexes)
│   ├── app/
│   │   ├── main.py                      # App factory, payload limit/access-log ASGI middleware, /mcp mount
│   │   ├── models.py & schemas.py       # SQLAlchemy 2 ORM models & Pydantic v2 wire contracts
│   │   ├── mcp_server.py                # FastMCP 14-tool server + McpAuthASGIApp Bearer middleware
│   │   ├── cli.py                       # `create-user`, `create-token`, `reindex` CLI commands
│   │   ├── routers/                     # health, auth, sync, pages, search_ai
│   │   └── services/                    # auth, pages (apply_change), merge, chunker, indexer, search, ai, ollama
│   └── tests/                           # Pytest suite (auth, sync, merge, chunker, search/AI, MCP, CLI)
└── apps/
    ├── macos/
    │   ├── Package.swift                # Zero-dependency Swift 6 package linking sqlite3
    │   ├── build.sh                     # Release binary + app bundle + ad-hoc codesign + DMG creation
    │   ├── Sources/NotesSyncCore/       # Markdown, InlineMarkdown, BlockOps, LocalStore (FTS5), PageTree, APIClient, SyncEngine
    │   ├── Sources/NotesSync/           # SwiftUI views, BlockNSTextView editor, Ask AI panel, ClaudeCodeConnector
    │   └── Tests/NotesSyncCoreTests/    # Unit tests + optional LiveServerTests
    └── android/
        ├── build.sh & make-key.sh       # Gradle wrapper/SDK runner (`test|debug|release`) + release keystore generator
        ├── markdown/                    # Pure JVM Kotlin module: §3 parser, serializer, block ops & fixture tests
        └── app/                         # Jetpack Compose UI, Room + FTS4, KeystoreCrypto, SyncEngine, SyncWorker
```

---

## Running the Test Suites

| Component | Command | Coverage |
|---|---|---|
| **Server** | `cd server` → `docker compose exec api python -m pytest` | Provisions isolated `notessync_test` DB via Alembic; tests auth/rate limits/token rotation, sync push/pull & 3-way merge, chunker, hybrid search & RRF, AI ask/transform stubs, MCP tools, and CLI. |
| **macOS** | `cd apps/macos` → `swift test` | Runs ~120 network-free tests across `NotesSyncCoreTests` (byte-for-byte Markdown fixtures + fuzzing, block operations, SQLite + FTS5, stubbed `URLProtocol` API client, fake-server sync engine & coordinator). Optional live test: `NOTESSYNC_LIVE_URL=http://my-server:8800 swift test --filter LiveServerTests`. |
| **Android** | `apps/android/build.sh test` | Runs `:markdown:test` (round-trip fixtures copied from `docs/fixtures/markdown/`, inline parsing, block editor ops) and `:app:testDebugUnitTest` (OkHttp `MockWebServer` API tests, `SyncEngineTest`, `PageTreeHelperTest`, `EditorStateMachineTest`). |

Additional macOS dev harnesses (`apps/macos/README.md`): `NOTESSYNC_SNAPSHOT=/tmp/shot.png .build/debug/NotesSync` renders deterministic UI scenes offscreen; `NOTESSYNC_SELFTEST=1 .build/debug/NotesSync` exercises real AppKit editor interactions end-to-end.

---

## License

MIT — see [`LICENSE`](LICENSE).
