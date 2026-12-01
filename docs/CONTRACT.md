# NotesSync AI: shared contract

This file is the single source of truth that the server, the macOS app, the Android app and the MCP
server are built against. If code and this file disagree, the code is wrong. Change this file first,
then every component.

NotesSync AI is a Notion-style note app: nested pages, a block editor, offline-first clients, a sync
server, and AI that can search, read and edit every note (through the apps and through MCP).

```
apps/macos     SwiftUI app (.dmg)            ┐
apps/android   Kotlin + Compose app (.apk)   ├── HTTP/JSON  ──>  server/  FastAPI + PostgreSQL (pgvector)
AI agents      MCP over Streamable HTTP      ┘                            + Ollama (embeddings, LLM)
```

---

## 1. Conventions

- Base path: every endpoint lives under `/api/v1`, except MCP at `/mcp` and the health check.
- JSON only, UTF-8, **snake_case** keys. Clients must ignore response fields they do not know
  (the server may add fields, e.g. `index_pending` in the health check).
- IDs: UUID v4 strings, lowercase, with hyphens. **Clients generate page IDs** (so pages can be created offline).
- Timestamps: RFC 3339 in UTC with milliseconds and a `Z`, e.g. `2026-12-01T16:20:00.123Z`.
  Parsers must also accept timestamps without milliseconds.
- Errors: HTTP status plus a body

  ```json
  { "error": { "code": "invalid_credentials", "message": "Wrong username or password." } }
  ```

  Codes used: `invalid_request` (400/422), `invalid_credentials` (401), `token_expired` (401),
  `unauthorized` (401), `forbidden` (403), `not_found` (404), `conflict` (409),
  `registration_closed` (403), `payload_too_large` (413), `rate_limited` (429),
  `ai_unavailable` (503), `internal` (500).
- Auth header: `Authorization: Bearer <token>`. A token is either a short-lived access JWT
  (from login) or a personal API token (`nsk_...`, for AI agents and scripts). Every endpoint
  except `/api/v1/health`, `/api/v1/auth/register`, `/api/v1/auth/login` and `/api/v1/auth/refresh`
  requires one.
- Limits: page `content` ≤ 1 MB, `title` ≤ 500 chars, push batch ≤ 100 changes, pull `limit` ≤ 500.
- The server URL is configured by the user in each app (default placeholder `http://your-server:8800`).
  It is plain HTTP inside a private network (Tailscale). Apps must allow cleartext HTTP to the
  configured host (macOS ATS exception, Android network security config).
- Default server port: **8800**.

---

## 2. Data model

### 2.1 Page

The only synced entity. A page is a note; pages nest through `parent_id` (a page with children is
also a normal page with its own content, like Notion).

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

| Field | Type | Notes |
|---|---|---|
| `id` | uuid | client-generated, immutable |
| `parent_id` | uuid \| null | null = top level. Must not create a cycle (server rejects with `invalid_request`). |
| `title` | string | may be empty (apps show "Untitled") |
| `icon` | string \| null | one emoji, or null |
| `content` | string | Markdown, see §3. Does **not** repeat the title. |
| `sort_order` | number (double) | order among siblings, ascending. Insert between a and b: `(a+b)/2`; append: `last + 1024`; first: `first - 1024`. Ties break by `created_at`, then `id`. |
| `is_favorite` | bool | shown in the Favorites section |
| `created_at` | timestamp | set by the creating client |
| `updated_at` | timestamp | last edit time, set by the editing client (or by the server for MCP/AI edits) |
| `deleted_at` | timestamp \| null | non-null = in Trash. Trashing a page trashes its subtree in the UI (children keep their own `deleted_at` null but are hidden because an ancestor is trashed). Restoring clears it. |
| `purged` | bool | true = permanently deleted tombstone (title/content emptied). Clients delete it locally. Never un-purged. |
| `rev` | int | server revision of this page, starts at 1, +1 for every accepted change. `0` on the client means "never synced". |
| `seq` | int | server-global change sequence number of the latest change to this page. Only the server sets it; clients store the highest one they have seen as their sync cursor. |

The server additionally keeps (not on the wire): owner `user_id`, full revision history
(`page_revisions`: id, rev, all fields, `device_id`, `source` = `app|mcp|ai|api`, `created_at`),
and the search index (§6).

### 2.2 User

```json
{ "id": "uuid", "username": "alice", "created_at": "..." }
```

Usernames: 3–32 chars, `[a-z0-9_.-]`, stored lower-case. Passwords: 8–256 chars, hashed with Argon2id.

---

## 3. Content format (Markdown subset)

Page content is Markdown. All three editors parse it into blocks and serialize blocks back to
Markdown, so they must agree on this subset. Anything else is kept as a plain paragraph and
round-trips unchanged.

| Block | Markdown | Notes |
|---|---|---|
| Heading 1/2/3 | `# `, `## `, `### ` | |
| Paragraph | plain text | consecutive non-blank lines form one paragraph (soft breaks kept) |
| Bulleted list item | `- ` | nesting: 2 spaces per level |
| Numbered list item | `1. ` | serializers write `1.` `2.` … in order; nesting: 3 spaces per level |
| To-do | `- [ ] ` / `- [x] ` | nesting like bullets |
| Quote | `> ` | multi-line: every line prefixed |
| Callout | `> [!NOTE]`, `> [!TIP]`, `> [!IMPORTANT]`, `> [!WARNING]`, `> [!CAUTION]` then `> text` lines | GitHub alert syntax; apps show an icon and tinted box |
| Code | fenced with ```` ``` ```` and optional language | content is never parsed |
| Divider | `---` | |
| Image | `![alt](url)` on its own line | display only in v1 (no uploads) |
| Table | GFM pipe table | display/edit as raw text in v1 |

Inline: `**bold**`, `*italic*`, `` `code` ``, `~~strike~~`, `[text](https://…)`, and page links
`[Title](page://<page-id>)` (clicking opens that page).

Canonical serialization (what serializers emit): blocks separated by one blank line, except list
items (bulleted, numbered and to-do, at any depth) that follow another list item, which are separated
by a single newline. A blank line between two list items is meaningful: it ends one list and starts
another, so parsers record it on the second item (e.g. `blank_line_before`) and serializers write it
back; new items created in the editor (Enter on a list item) have no blank line before them. A single
trailing newline ends non-empty content (empty content is the empty string); no trailing spaces.
Nested items are indented by the width of the parent's marker: 2 spaces under `- ` and `- [ ] `,
3 spaces under `1. `…`9. `, 4 under `10. `…`99. `. Numbered items are renumbered 1, 2, 3… within each
run of numbered siblings (a blank line or a non-numbered sibling starts a new run). Round-trip fixtures live in
`docs/fixtures/markdown/`; every editor's parser + serializer must reproduce each fixture
byte-for-byte.

---

## 4. Auth

### `POST /api/v1/auth/register`
Request `{ "username": "alice", "password": "…", "device_name": "MacBook" }`
→ `201` with the same body as login. Allowed only when the server has **no users yet** or
`ALLOW_REGISTRATION=true`; otherwise `403 registration_closed`.

### `POST /api/v1/auth/login`
Request `{ "username": "alice", "password": "…", "device_name": "Pixel" }` →
```json
{
  "user": { "id": "…", "username": "alice", "created_at": "…" },
  "access_token": "<JWT>",
  "refresh_token": "<opaque>",
  "expires_in": 3600
}
```
Wrong username or password → `401 invalid_credentials` (same message for both). Five failures for
a username within 15 minutes → `429 rate_limited` for 15 minutes.

### `POST /api/v1/auth/refresh`
Request `{ "refresh_token": "…" }` → same body as login, with a **new** refresh token (rotation; the
old one stops working). Unknown/expired/reused → `401 unauthorized` (client must log in again).
Refresh tokens last 90 days. Access tokens last 1 hour; an expired one gives `401 token_expired`, and
the client refreshes once and retries.

### `POST /api/v1/auth/logout`
Request `{ "refresh_token": "…" }` → `204`.

### `GET /api/v1/me` → `{ "user": {…} }`

### Personal API tokens (for AI agents / MCP)
- `POST /api/v1/tokens` `{ "name": "Claude on Mac" }` → `201 { "id", "name", "token": "nsk_…", "created_at" }`
  (the token is shown only once; stored hashed).
- `GET /api/v1/tokens` → `{ "tokens": [ { "id", "name", "created_at", "last_used_at" } ] }`
- `DELETE /api/v1/tokens/{id}` → `204`

Server CLI (run inside the server container): `create-user <username>` (prompts for a password),
`create-token <username> <name>`, `reindex [--all]`.

---

## 5. Sync

Clients are offline-first: they keep every page in a local database, edit locally, and sync with
push-then-pull. The server is the authority on `rev` and `seq`.

### 5.1 Client-side state per page
- all wire fields, plus
- `base_rev`: the server `rev` the local edits are based on (0 = created locally, never synced),
- `dirty`: bool, local changes not yet accepted by the server,
- `local_version`: int, incremented on every local edit (to detect edits made while a push was in flight).

Per account: `cursor` = highest `seq` received (start at 0), and a stable `device_id` (uuid, generated once).

### 5.2 `POST /api/v1/sync/push`
```json
{
  "device_id": "…",
  "changes": [
    { "id": "…", "base_rev": 3, "parent_id": null, "title": "…", "icon": null,
      "content": "…", "sort_order": 1024.0, "is_favorite": false,
      "created_at": "…", "updated_at": "…", "deleted_at": null, "purged": false }
  ]
}
```
A change always carries the **full current state** of the page (not a diff). Response:
```json
{
  "results": [
    { "id": "…", "status": "applied", "page": { …server state… }, "conflict_copy": null, "error": null }
  ],
  "cursor": 130
}
```
`status` per change:
- `applied`: `base_rev` equalled the server `rev` (or the page was new); stored as-is with `rev + 1`.
  Re-pushing a change identical to the server state is a no-op that also returns `applied` (idempotent retries).
- `merged`: the client was behind. The server merged with its revision history: for each field the
  client changed relative to `base_rev`, the client's value wins unless the server also changed that
  field since `base_rev`, in which case the later `updated_at` wins; for `content`, a line-based
  three-way merge (base = content at `base_rev`, ours = server, theirs = client). Clean merge → stored
  with `rev + 1`; `page` is the merged result, which the client must adopt.
- `conflict`: the three-way content merge had overlapping edits. The server keeps its own content in
  the page, applies non-conflicting field changes, and creates a **conflict copy**: a new page (new id,
  same parent, `sort_order` just after the original, title `"<title> (conflict copy)"`) holding the
  client's content. Both are returned (`page`, `conflict_copy`); the client adopts both.
- `rejected`: invalid change (e.g. cycle, too large, purged page); `error` explains. The client keeps
  its local copy, marks it not dirty and shows an error badge on it. `error` is a **string** (or
  null): an error code, optionally followed by `": "` and a human-readable detail, e.g. `"not_found"`,
  `"cycle: parent_id creates a cycle"`, `"too_large: content exceeds 1 MB"`,
  `"purged: parent page has been permanently deleted"`, `"invalid_base_rev: …"`. Clients show the
  detail (or the code) and must not fail on codes they do not know.
- `POST /api/v1/auth/logout` needs the access token in the `Authorization` header as well as the
  refresh token in the body; clients treat any failure of logout as success (they wipe local data anyway).
- `purged: true` in a change permanently deletes the page and all its descendants (tombstones).

### 5.3 `GET /api/v1/sync/pull?since=<seq>&limit=500`
```json
{ "pages": [ { …page… } ], "cursor": 130, "has_more": false }
```
Returns every page (including trashed pages and tombstones) whose `seq > since`, ordered by `seq`.
`cursor` is the highest `seq` in this batch (or `since` if empty). Repeat while `has_more`.

### 5.4 Client algorithm
1. **Push** all dirty pages (batches of ≤100). For each result: replace the local page with
   `result.page` and set `base_rev = page.rev`; clear `dirty` **only if** `local_version` has not
   changed since the push began (otherwise keep the local edits, keep `dirty`, and set
   `base_rev = page.rev` so the next push merges server-side). Insert `conflict_copy` if present.
2. **Pull** from `cursor`. For each page: if the local copy is not dirty, overwrite it and set
   `base_rev = rev`; if it is dirty, leave the local fields and `base_rev` alone (the next push will
   merge). Delete purged pages locally. Save `cursor`.
3. When to sync: at launch/login, ~2 s after the last edit (debounced), every 60 s while the app is in
   the foreground, when connectivity returns, and on a manual "Sync now". Android also schedules a
   periodic background sync (WorkManager, 15 min, network required).
4. Sync status shown in the UI: `synced` / `syncing` / `offline` (server unreachable) / `error`
   (e.g. needs login), plus a count of pending changes and conflicts.

---

## 6. Search and AI (server)

### 6.1 Indexing
After every accepted change, the server (re)indexes the page in the background (debounced ~2 s):
- **Chunking** (Markdown-aware): split into sections at headings, keeping the heading path
  (e.g. `["Ideas", "Mobile"]`); split long sections at block boundaries (paragraph, list, code fence;
  never inside a code fence) into chunks of ~1200 chars (hard max 2000) with ~150 chars of overlap
  from the previous chunk. Short pages are one chunk. Every chunk is embedded as
  `"<page title> > <heading path>\n\n<chunk text>"`.
- **Full-text**: PostgreSQL `tsvector` (config `simple`, with `unaccent`) on title (weight A),
  headings (B) and text (C), plus `pg_trgm` on titles for fuzzy matching.
- **Vectors**: Ollama embeddings (default model `bge-m3`, 1024 dims) in a pgvector column with an
  HNSW index (cosine).
- Trashed and purged pages are removed from the index (search can include trash on request).

### 6.2 `GET /api/v1/search?q=<text>&mode=hybrid|keyword|semantic&limit=20&include_trash=false`
```json
{
  "results": [
    { "page_id": "…", "title": "…", "icon": "💡", "heading_path": ["Ideas"],
      "snippet": "…with <mark>matched</mark> words…", "score": 0.031, "chunk_id": "…" }
  ],
  "mode": "hybrid"
}
```
`hybrid` = reciprocal rank fusion (k = 60) of keyword and semantic results, one result per page
(best chunk). If embeddings are unavailable, `hybrid` falls back to `keyword` and the response says
`"mode": "keyword"`.

### 6.3 AI endpoints (LLM via Ollama, default model `qwen2.5:7b`, configurable)
- `POST /api/v1/ai/ask` `{ "question": "…", "page_id": null, "limit": 8 }` →
  `{ "answer": "<markdown>", "sources": [ { "page_id", "title", "heading_path", "snippet" } ], "model": "…" }`.
  Retrieval-augmented: hybrid search (scoped to `page_id` and its subtree if given), then the LLM
  answers only from those chunks and cites them as `[1]`, `[2]`… matching `sources` order.
- `POST /api/v1/ai/transform` `{ "action": "summarize|improve|fix_grammar|shorter|longer|continue|action_items|explain|translate|custom", "text": "…", "instruction": "…optional…", "page_id": null }`
  → `{ "result": "<markdown>", "model": "…" }`. Used by the editors' AI menu on a selection or a whole page.
- `GET /api/v1/pages/{id}/related?limit=5` → `{ "results": [ same shape as search results ] }`
  (nearest pages by embedding, excluding itself).
- `GET /api/v1/ai/status` →
  `{ "embeddings": { "model": "bge-m3", "ready": true }, "llm": { "model": "qwen2.5:7b", "ready": true }, "index": { "pages": 42, "chunks": 180, "pending": 0 } }`

If Ollama is down: AI endpoints return `503 ai_unavailable`; search falls back to keyword.

### 6.4 Pages REST (used by MCP internally and by scripts)
- `GET /api/v1/pages?parent_id=<id|root>&include_trash=false` → `{ "pages": [ page without content, plus "child_count" ] }`
- `GET /api/v1/pages/{id}` → `{ "page": {…} }`
These are read-only; all writes go through sync push or MCP (both use the same server-side service,
so every write creates a revision, bumps `seq` and syncs to every device).

### 6.5 Health
`GET /api/v1/health` (no auth) → `{ "status": "ok", "version": "0.1.0", "db": true, "ollama": true }`

---

## 7. MCP server

Mounted at `/mcp` on the same server, **Streamable HTTP** transport, auth with a personal API token
(`Authorization: Bearer nsk_…`). Every write is a normal revision with `source = "mcp"` and syncs to
all devices. Tools (all IDs are page UUIDs; outputs are concise text/Markdown so an LLM can read them):

| Tool | Input | Does |
|---|---|---|
| `list_pages` | `parent_id?` (omit = top level), `include_trash?` | children with id, icon, title, child count, updated_at |
| `get_page_tree` | `root_id?`, `max_depth?` (default 3) | indented outline of the hierarchy with ids |
| `search_notes` | `query`, `mode?` (hybrid), `limit?` (10) | ranked results with page id, title, heading path, snippet |
| `read_page` | `page_id`, `with_line_numbers?` (false) | title, icon, parent, rev, updated_at, children list, full Markdown content |
| `create_page` | `title`, `content?`, `parent_id?`, `icon?` | creates; returns id and rev |
| `update_page` | `page_id`, `title?`, `content?`, `icon?`, `is_favorite?`, `expected_rev?` | full replace of the given fields; if `expected_rev` is given and stale → error explaining the current rev |
| `edit_page` | `page_id`, `edits: [{old_text, new_text}]`, `expected_rev?` | exact find-and-replace edits applied in order; each `old_text` must match exactly once (else nothing is applied and the error says which edit failed and why) |
| `append_to_page` | `page_id`, `content`, `under_heading?` | appends at the end, or at the end of the named section |
| `move_page` | `page_id`, `new_parent_id?` (null = top level), `after_page_id?` | moves in the tree / reorders |
| `delete_page` | `page_id`, `permanent?` (false) | moves to Trash (or purges) |
| `restore_page` | `page_id` | restores from Trash |
| `list_recent` | `limit?` (10) | recently edited pages |
| `find_related` | `page_id`, `limit?` (5) | semantically related pages |
| `ask_notes` | `question`, `page_id?` | server-side RAG answer with sources (optional helper; the calling AI can also search and read itself) |

MCP server instructions (sent on initialize) explain the Markdown subset (§3), that `search_notes`
then `read_page` is the normal way to find things, and that `edit_page` is preferred for small edits.

---

## 8. Client features (both apps)

Both apps implement the same product. Look and feel: calm and minimal like Notion: a sidebar plus a
wide editor, a neutral palette with one accent, light and dark mode following the system.

1. **Login screen**: server URL, username, password; "Create account" (register); errors shown
   inline. Tokens in the Keychain (macOS) / Android Keystore-backed encrypted storage. The app stays
   usable offline after the first login.
2. **Sidebar**: Search, Favorites, the page tree (expand/collapse, drag to reorder/nest on macOS,
   long-press menu on Android), "+ New page", Trash, Settings, and a sync status line.
3. **Editor**: emoji icon + big title, then a block editor over the §3 Markdown: Enter makes a new
   block (continuing lists/to-dos), Backspace at the start of an empty block removes it, Markdown
   shortcuts while typing (`# `, `- `, `1. `, `[] `, `> `, ```` ``` ````, `---`), a `/` slash menu to
   insert or turn into any block type, to-do checkboxes, inline formatting, page links. Sub-pages are
   listed at the bottom of the page and can be added from there. Autosave on every edit.
4. **Search**: Cmd+K (macOS) / search screen (Android). Online: server hybrid search; offline: local
   full-text search (SQLite FTS5 on macOS, Room FTS4 on Android) over title + content.
5. **AI**: an "Ask AI" panel (questions over all notes or the current page, answer with clickable
   source links), AI actions on the current page or selection (summarize, improve, fix grammar,
   shorter, longer, continue writing, action items, translate, custom instruction) whose result can
   be inserted below or replace the selection, and a "Related pages" list. AI needs the server
   (show a clear "AI needs a connection" state offline).
6. **Trash**: restore, delete forever.
7. **Settings**: server URL, account, sync now, last sync time, pending changes, log out, and
   **"AI access" (create/revoke personal API tokens, with copyable MCP setup snippets)**.
8. **Conflicts**: conflict copies appear next to the original with a badge.
