# NotesSync AI Sync Server

Backend sync and API server for NotesSync AI (Part 1: Auth, Sync, Pages REST, Health, Search/AI schema & stubs).

## Stack

- Python 3.13, FastAPI, Uvicorn
- PostgreSQL 17 with `pgvector`, `pg_trgm`, `unaccent`
- SQLAlchemy 2 (async) + `asyncpg`, Alembic
- Argon2id (`argon2-cffi`), HS256 JWT (`PyJWT`), three-way line merge (`merge3`)

## Configuration

Copy `.env.example` to `.env` and fill in secrets:

```bash
cd server
cp .env.example .env
```

Key settings in `server/.env`:

| Variable | Purpose | Default / Example |
|---|---|---|
| `POSTGRES_USER` | Postgres superuser/app user for Compose `db` | `notessync` |
| `POSTGRES_PASSWORD` | Postgres password (set a strong random value) | — |
| `POSTGRES_DB` | Primary database name | `notessync` |
| `DATABASE_URL` | Async SQLAlchemy connection string | `postgresql+asyncpg://notessync:<pw>@127.0.0.1:5433/notessync` |
| `JWT_SECRET` | HS256 signing secret (`openssl rand -hex 32`) | — |
| `ALLOW_REGISTRATION` | Allow anyone to call `/api/v1/auth/register` (`false` still allows the very first user) | `false` |
| `ACCESS_TOKEN_TTL` | Access JWT lifetime in seconds | `3600` |
| `REFRESH_TOKEN_TTL_DAYS` | Refresh token lifetime in days | `90` |
| `OLLAMA_URL` | Ollama base URL (checked by `/api/v1/health`) | `http://127.0.0.1:11434` |
| `EMBED_MODEL` | Embedding model name for Part 2 | `bge-m3` |
| `LLM_MODEL` | LLM model name for Part 2 | `qwen2.5:7b` |
| `PORT` | HTTP listen port | `8800` |
| `LOG_LEVEL` | Python logging level (`DEBUG`, `INFO`, `WARNING`, `ERROR`) | `INFO` |

## Running with Docker Compose

Start PostgreSQL and the API server (Alembic migrations run automatically on startup):

```bash
cd server
docker compose up -d --build
```

Verify health:

```bash
curl http://127.0.0.1:8800/api/v1/health
```

Expected output:

```json
{"status":"ok","version":"0.1.0","db":true,"ollama":true}
```

View logs:

```bash
docker compose logs -f api
```

## Creating the First User & API Tokens

With `ALLOW_REGISTRATION=false`, either:

1. Register the first user via `POST /api/v1/auth/register` (allowed automatically when the database has zero users), **or**
2. Use the server CLI inside the `api` container:

```bash
# Interactive password prompt
docker compose exec api python -m app.cli create-user alice

# Non-interactive via stdin
printf '%s\n' 'my-strong-password' | docker compose exec -T api python -m app.cli create-user alice --password-stdin
```

### CLI Reference

Run commands inside the running `api` container (`cd server`):

```bash
# Create a user
docker compose exec api python -m app.cli create-user <username> [--password-stdin]

# Create a personal API token (nsk_...) for scripts or MCP
docker compose exec api python -m app.cli create-token <username> "Claude on Mac"

# Enqueue unindexed pages into index_queue (or all non-purged pages with --all)
docker compose exec api python -m app.cli reindex [--all]
```

## Backing Up and Restoring (`pg_dump`)

Postgres is exposed only on `127.0.0.1:5433` and persists data in the `notessync_pgdata` volume.

Back up to a compressed custom-format dump:

```bash
cd server
docker compose exec -T db sh -c 'pg_dump -U "$POSTGRES_USER" -d "$POSTGRES_DB" -Fc' > notessync_$(date +%Y%m%d_%H%M%S).dump
```

Restore from a dump into a running `db` container:

```bash
docker compose exec -T db sh -c 'pg_restore -U "$POSTGRES_USER" -d "$POSTGRES_DB" --clean --if-exists' < notessync_backup.dump
```

## Running Tests

Tests run against a separate `notessync_test` database on the Compose `db` service (created automatically by `tests/conftest.py`):

```bash
cd server
docker compose exec api python -m pytest
```
