# NotesSync AI — MCP Server Guide

NotesSync AI exposes a built-in **Model Context Protocol (MCP)** server over **Streamable HTTP** at `/mcp` on the sync server (default port `8800`). Any MCP-compatible AI client (such as Claude Code or Claude Desktop) can search, read, create, edit, organize, and ask questions about your notes.

Every write made through MCP goes through the exact same page service as sync: it creates a `page_revisions` entry (`source = "mcp"`), increments `rev` and `seq`, queues background re-indexing, and syncs to your macOS and Android apps automatically.

---

## 1. Create a Personal API Token (`nsk_…`)

MCP clients authenticate using `Authorization: Bearer <token>` with a personal API token (`nsk_…`) or an access JWT. Personal API tokens do not expire and can be revoked individually at any time.

### Option A: Using the server CLI

Run inside `server/`:

```bash
docker compose exec api python -m app.cli create-token <username> "Claude Code"
```

Example output:

```text
Created token 'Claude Code' (id=3b9e...) for 'alice'.
Token (shown once): nsk_AbCdEf...
```

### Option B: Using the REST API (or app Settings → AI access)

1. Log in (if you do not already have an access JWT):

```bash
curl -s -X POST http://<server>:8800/api/v1/auth/login \
  -H "Content-Type: application/json" \
  -d '{"username":"alice","password":"your-password","device_name":"CLI"}'
```

2. Create a token:

```bash
curl -s -X POST http://<server>:8800/api/v1/tokens \
  -H "Authorization: Bearer <access_jwt>" \
  -H "Content-Type: application/json" \
  -d '{"name":"Claude Code"}'
```

Response (`201 Created`):

```json
{
  "id": "b1f2d9b8-...",
  "name": "Claude Code",
  "token": "nsk_...",
  "created_at": "2026-12-01T16:30:00.123Z"
}
```

Save the `nsk_…` token immediately; it is stored hashed and shown only once. To revoke a token later, call `DELETE /api/v1/tokens/{id}`.

---

## 2. Connect Claude Code

Run:

```bash
claude mcp add --transport http notessync http://<server>:8800/mcp \
  --header "Authorization: Bearer <token>"
```

Replace `<server>` with your server's hostname or Tailscale IP (e.g. `127.0.0.1` or `notes-box.tailnet.ts.net`) and `<token>` with your `nsk_…` token.

Verify the connection in Claude Code with `/mcp` or ask Claude to call `list_pages` or `search_notes`.

---

## 3. Connect Claude Desktop

Claude Desktop spawns local stdio MCP servers via `claude_desktop_config.json`:
- macOS: `~/Library/Application Support/Claude/claude_desktop_config.json`
- Linux: `~/.config/Claude/claude_desktop_config.json`
- Windows: `%APPDATA%\Claude\claude_desktop_config.json`

### Using `mcp-remote` (works over plain HTTP on Tailscale / localhost)

```json
{
  "mcpServers": {
    "notessync": {
      "command": "npx",
      "args": [
        "-y",
        "mcp-remote",
        "http://<server>:8800/mcp",
        "--allow-http",
        "--header",
        "Authorization: Bearer <token>"
      ]
    }
  }
}
```

> **Note:** `--allow-http` is required by `mcp-remote` when connecting to non-`localhost` plain HTTP URLs inside a private Tailscale network. If you terminate TLS in front of port `8800` (e.g. via `tailscale serve`), use `https://...` and you can also connect directly as a native Remote MCP integration if your Claude Desktop version supports custom remote URLs with Bearer headers.

Restart Claude Desktop after saving `claude_desktop_config.json`.

---

## 4. Available Tools

All page IDs are lowercase UUID v4 strings.

| Tool | Inputs | Description |
|---|---|---|
| `list_pages` | `parent_id?`, `include_trash?` (`false`) | List direct children of `parent_id` (omit/`"root"` for top-level pages) with id, icon, title, child count, and `updated_at`. |
| `get_page_tree` | `root_id?`, `max_depth?` (`3`) | Return an indented Markdown outline of active pages with IDs. |
| `search_notes` | `query`, `mode?` (`"hybrid"`), `limit?` (`10`) | Search notes (`hybrid`, `keyword`, or `semantic`), returning page IDs, titles, heading paths, scores, and snippets. |
| `read_page` | `page_id`, `with_line_numbers?` (`false`) | Read page metadata (`rev`, `parent_id`, `updated_at`), child pages, and full Markdown content. |
| `create_page` | `title`, `content?` (`""`), `parent_id?`, `icon?` | Create a new page and return its `id` and `rev`. |
| `update_page` | `page_id`, `title?`, `content?`, `icon?`, `is_favorite?`, `expected_rev?` | Replace specified fields on a page. Pass `expected_rev` to fail fast if a device edited the page since your last read. |
| `edit_page` | `page_id`, `edits: [{old_text, new_text}]`, `expected_rev?` | Atomically apply ordered exact find-and-replace edits. Each `old_text` must match **exactly once** (otherwise zero edits are applied and an error explains why). |
| `append_to_page` | `page_id`, `content`, `under_heading?` | Append Markdown to the end of the page or the end of a specific heading section. |
| `move_page` | `page_id`, `new_parent_id?` (`null`), `after_page_id?` | Reparent (omit/`null` for top level) and/or reorder a page right after a sibling. Rejects cycles. |
| `delete_page` | `page_id`, `permanent?` (`false`) | Move a page to Trash, or permanently purge the page and its subtree when `permanent=true`. |
| `restore_page` | `page_id` | Restore a trashed page from Trash. |
| `list_recent` | `limit?` (`10`) | List the most recently updated active pages. |
| `find_related` | `page_id`, `limit?` (`5`) | Find semantically similar pages using pgvector embeddings. |
| `ask_notes` | `question`, `page_id?` | Server-side RAG answer grounded in your notes (or scoped to `page_id`'s subtree) with `[n]` citations. |

---

## 5. Tool Call Examples

### Search and read

```json
{
  "name": "search_notes",
  "arguments": {
    "query": "sync conflict merge",
    "mode": "hybrid",
    "limit": 5
  }
}
```

```json
{
  "name": "read_page",
  "arguments": {
    "page_id": "4f0c2a8e-8a39-4a8e-9a7e-0f6d1c2b3a4d",
    "with_line_numbers": true
  }
}
```

### Create and make an atomic targeted edit

```json
{
  "name": "create_page",
  "arguments": {
    "title": "Q4 Release Checklist",
    "icon": "🚀",
    "content": "# Tasks\n\n- [ ] Finalize API docs\n- [ ] Run load tests\n"
  }
}
```

```json
{
  "name": "edit_page",
  "arguments": {
    "page_id": "4f0c2a8e-8a39-4a8e-9a7e-0f6d1c2b3a4d",
    "expected_rev": 1,
    "edits": [
      {
        "old_text": "- [ ] Finalize API docs",
        "new_text": "- [x] Finalize API docs"
      }
    ]
  }
}
```

### Append under a heading

```json
{
  "name": "append_to_page",
  "arguments": {
    "page_id": "4f0c2a8e-8a39-4a8e-9a7e-0f6d1c2b3a4d",
    "under_heading": "Tasks",
    "content": "- [ ] Tag release v0.1.0"
  }
}
```

### Ask a scoped question

```json
{
  "name": "ask_notes",
  "arguments": {
    "question": "What tasks are still open?",
    "page_id": "4f0c2a8e-8a39-4a8e-9a7e-0f6d1c2b3a4d"
  }
}
```
