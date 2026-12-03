<div align="center">
  <h1>NotesSync AI</h1>
  <p>Offline-first notes on your own server — for macOS, Android, and AI.</p>
  <br>
  <img src="docs/images/mac-page.png" alt="NotesSync AI editor and page tree on macOS" width="820">
</div>

<br>

**Offline-first apps.** Native SwiftUI (macOS 14+ Apple silicon, SQLite FTS5) and Jetpack Compose (Android 10+, Room FTS4, WorkManager) with a block editor, `⌘K` search, and three-way merge sync.

**Hybrid search and local AI.** FastAPI and PostgreSQL (`pgvector`) power Markdown-aware chunking, keyword + `bge-m3` search (RRF), cited `qwen2.5:7b` answers, and AI rewrite actions.

**14 MCP tools at `/mcp`.** Connect Claude Code in one click on macOS or use `nsk_` personal tokens — every agent edit creates a revision and syncs to every device.

<br>

## Quick start

1. **Pull the local models** with [Ollama](https://ollama.com):

   ```bash
   ollama pull bge-m3
   ollama pull qwen2.5:7b
   ```

2. **Start the server** on port `8800` (update `POSTGRES_PASSWORD` and `JWT_SECRET` in `server/.env`, and keep it on a private network like Tailscale):

   ```bash
   cd server && cp .env.example .env && docker compose up -d --build
   ```

3. **Install an app** from [Release v0.1.0](https://github.com/OpenVibes/notessync-ai/releases/tag/v0.1.0) (macOS DMG or Android APK) and sign in at `http://my-server:8800`.

4. **Connect Claude Code** in **Settings → AI access** on macOS, or from a terminal with an `nsk_` token:

   ```bash
   claude mcp add --transport http notessync http://my-server:8800/mcp --header "Authorization: Bearer nsk_..."
   ```

<details>
<summary>Build from source</summary>

```bash
apps/macos/build.sh                # macOS .app & .dmg (Apple silicon, Swift 6)
apps/android/build.sh release      # Android APK; also supports: test, debug
```

</details>

<br>

---

<p align="center">
  <a href="https://github.com/OpenVibes/notessync-ai/releases/tag/v0.1.0">Releases</a> ·
  <a href="docs/CONTRACT.md">Spec</a> ·
  <a href="docs/MCP.md">MCP Guide</a> ·
  <a href="server/README.md">Server</a> ·
  <a href="apps/macos/README.md">macOS</a> ·
  <a href="apps/android/">Android</a> ·
  <a href="LICENSE">MIT License</a>
</p>
