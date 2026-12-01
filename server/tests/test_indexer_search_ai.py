from __future__ import annotations

import hashlib
import json
import logging
import math
import uuid
from collections.abc import Callable
from datetime import datetime, timedelta, timezone
from typing import Any

import httpx
import pytest
from httpx import ASGITransport, AsyncClient
from sqlalchemy import select, update
from sqlalchemy.ext.asyncio import AsyncEngine, AsyncSession, async_sessionmaker

from app.config import Settings
from app.main import create_app
from app.models import IndexQueue, Page, PageChunk
from app.services.indexer import IndexWorker
from app.services.ollama import OllamaClient


def _ts(dt: datetime) -> str:
    utc = dt.astimezone(timezone.utc)
    return f"{utc:%Y-%m-%dT%H:%M:%S}.{utc.microsecond // 1000:03d}Z"


def _topic_vector(text: str, dim: int = 1024) -> list[float]:
    lowered = text.lower()
    vec = [0.0] * dim
    topics = [
        ("kubernetes", 0),
        ("docker", 0),
        ("container", 0),
        ("deploy", 0),
        ("pod", 0),
        ("sync", 1),
        ("merge", 1),
        ("offline", 1),
        ("conflict", 1),
        ("pasta", 2),
        ("recipe", 2),
        ("garlic", 2),
        ("cooking", 2),
        ("cafe", 3),
        ("espresso", 3),
    ]
    matched = False
    for kw, idx in topics:
        if kw in lowered:
            vec[idx] += 1.0
            matched = True
    if not matched:
        digest = hashlib.sha256(lowered.encode("utf-8")).digest()
        bucket = 10 + (int.from_bytes(digest[:4], "big") % (dim - 10))
        vec[bucket] = 1.0

    norm = math.sqrt(sum(x * x for x in vec))
    return [x / norm for x in vec] if norm > 0 else vec


class FakeOllamaServer:
    def __init__(self, *, embed_dim: int = 1024) -> None:
        self.embed_dim = embed_dim
        self.down = False
        self.embed_calls: list[list[str]] = []
        self.chat_calls: list[dict[str, Any]] = []
        self.next_chat_answer: str | None = None
        self.stream_chunks: list[str] | None = None

    def make_client(self, settings: Settings) -> OllamaClient:
        transport = httpx.MockTransport(self._handle)
        http_client = httpx.AsyncClient(transport=transport, base_url="http://mock-ollama")
        return OllamaClient(
            base_url="http://mock-ollama",
            embed_model=settings.embed_model,
            llm_model=settings.llm_model,
            embed_dim=settings.embed_dim,
            llm_num_ctx=settings.llm_num_ctx,
            embed_timeout=settings.ollama_embed_timeout_seconds,
            llm_timeout=settings.ollama_llm_timeout_seconds,
            cache_size=settings.embed_cache_size,
            http_client=http_client,
        )

    def _handle(self, request: httpx.Request) -> httpx.Response:
        if self.down:
            raise httpx.ConnectError("mock ollama offline", request=request)

        if request.url.path == "/api/tags":
            return httpx.Response(
                200,
                json={
                    "models": [
                        {"name": "bge-m3:latest"},
                        {"name": "qwen2.5:7b"},
                    ]
                },
            )

        if request.url.path == "/api/embed":
            payload = json.loads(request.content.decode("utf-8"))
            inputs = payload.get("input", [])
            if isinstance(inputs, str):
                inputs = [inputs]
            self.embed_calls.append(list(inputs))
            embeddings = [_topic_vector(t, dim=self.embed_dim) for t in inputs]
            return httpx.Response(200, json={"embeddings": embeddings})

        if request.url.path == "/api/chat":
            payload = json.loads(request.content.decode("utf-8"))
            self.chat_calls.append(payload)
            stream = bool(payload.get("stream", False))
            answer = (
                self.next_chat_answer
                if self.next_chat_answer is not None
                else "Summary answer from notes [1]."
            )
            if not stream:
                return httpx.Response(
                    200,
                    json={"message": {"role": "assistant", "content": answer}, "done": True},
                )

            pieces = self.stream_chunks or [answer[:12], answer[12:]]
            lines = [
                json.dumps({"message": {"role": "assistant", "content": p}, "done": False})
                for p in pieces
                if p
            ]
            lines.append(json.dumps({"message": {"role": "assistant", "content": ""}, "done": True}))
            body = ("\n".join(lines) + "\n").encode("utf-8")
            return httpx.Response(
                200,
                content=body,
                headers={"Content-Type": "application/x-ndjson"},
            )

        return httpx.Response(404, json={"error": "not found"})


async def _register(client: AsyncClient, username: str) -> tuple[str, uuid.UUID]:
    resp = await client.post(
        "/api/v1/auth/register",
        json={"username": username, "password": "password123", "device_name": "Mac"},
    )
    assert resp.status_code == 201
    data = resp.json()
    return data["access_token"], uuid.UUID(data["user"]["id"])


async def _push_page(
    client: AsyncClient,
    token: str,
    *,
    page_id: str | None = None,
    base_rev: int = 0,
    parent_id: str | None = None,
    title: str = "Note",
    icon: str | None = None,
    content: str = "",
    sort_order: float = 1024.0,
    deleted_at: str | None = None,
    purged: bool = False,
) -> dict[str, Any]:
    pid = page_id or str(uuid.uuid4())
    now = _ts(datetime.now(timezone.utc))
    resp = await client.post(
        "/api/v1/sync/push",
        json={
            "device_id": str(uuid.uuid4()),
            "changes": [
                {
                    "id": pid,
                    "base_rev": base_rev,
                    "parent_id": parent_id,
                    "title": title,
                    "icon": icon,
                    "content": content,
                    "sort_order": sort_order,
                    "is_favorite": False,
                    "created_at": now,
                    "updated_at": now,
                    "deleted_at": deleted_at,
                    "purged": purged,
                }
            ],
        },
        headers={"Authorization": f"Bearer {token}"},
    )
    assert resp.status_code == 200
    res = resp.json()["results"][0]
    assert res["status"] in ("applied", "merged")
    return res["page"]


async def _flush_queue(
    worker: IndexWorker,
    db_session: AsyncSession,
) -> int:
    # Fast-forward enqueued_at past debounce so tests run immediately without sleeping 2s
    await db_session.execute(
        update(IndexQueue).values(
            enqueued_at=datetime.now(timezone.utc) - timedelta(seconds=10)
        )
    )
    await db_session.commit()
    return await worker.process_once()


async def test_indexer_debounce_skip_unchanged_hash_backoff_and_trash(
    db_engine: AsyncEngine,
    session_factory: async_sessionmaker[AsyncSession],
    db_session: AsyncSession,
    make_settings: Callable[..., Settings],
) -> None:
    cfg = make_settings(index_debounce_seconds=2.0)
    fake_ollama = FakeOllamaServer()
    ollama_client = fake_ollama.make_client(cfg)
    app = create_app(cfg)
    app.state.db_engine = db_engine
    app.state.session_factory = session_factory
    app.state.ollama_client = ollama_client

    worker = IndexWorker(
        engine=db_engine,
        session_factory=session_factory,
        ollama=ollama_client,
        settings=cfg,
        is_semantic_enabled=lambda: bool(app.state.semantic_enabled),
        disable_semantic=lambda: setattr(app.state, "semantic_enabled", False),
    )

    try:
        async with AsyncClient(
            transport=ASGITransport(app=app), base_url="http://testserver"
        ) as client:
            tok, uid = await _register(client, "alice")
            p_multi = await _push_page(
                client,
                tok,
                title="Multi Section",
                content="# Part One\n\nAlpha content stays unchanged.\n\n# Part Two\n\nBeta content initial.\n",
            )
            pid = uuid.UUID(p_multi["id"])

            # Respects 2s debounce: immediate process_once handles 0 items
            assert await worker.process_once() == 0

            # Once debounce window passes, both chunks are embedded
            assert await _flush_queue(worker, db_session) == 1
            assert len(fake_ollama.embed_calls) == 1
            assert len(fake_ollama.embed_calls[0]) == 2

            # Edit ONLY Part Two -> Part One's content_hash is unchanged and NOT re-embedded
            fake_ollama.embed_calls.clear()
            await _push_page(
                client,
                tok,
                page_id=p_multi["id"],
                base_rev=1,
                title="Multi Section",
                content="# Part One\n\nAlpha content stays unchanged.\n\n# Part Two\n\nBeta content UPDATED.\n",
            )
            assert await _flush_queue(worker, db_session) == 1
            assert len(fake_ollama.embed_calls) == 1
            assert len(fake_ollama.embed_calls[0]) == 1
            assert "Beta content UPDATED" in fake_ollama.embed_calls[0][0]

            # If Ollama is down, queue row stays pending + text chunks still indexed for keyword search
            fake_ollama.down = True
            p_offline = await _push_page(
                client,
                tok,
                title="Offline Note",
                content="Indexed while Ollama is down.\n",
            )
            assert await _flush_queue(worker, db_session) == 1
            pending_row = await db_session.scalar(
                select(IndexQueue).where(IndexQueue.page_id == uuid.UUID(p_offline["id"]))
            )
            assert pending_row is not None
            kw_resp = await client.get(
                "/api/v1/search?q=Offline&mode=hybrid",
                headers={"Authorization": f"Bearer {tok}"},
            )
            assert kw_resp.status_code == 200
            assert kw_resp.json()["mode"] == "keyword"
            assert [r["page_id"] for r in kw_resp.json()["results"]] == [p_offline["id"]]

            # Recover Ollama and clear backoff -> next process_once embeds & clears queue
            fake_ollama.down = False
            worker._backoff.clear()
            assert await _flush_queue(worker, db_session) == 1
            assert (
                await db_session.scalar(
                    select(IndexQueue).where(IndexQueue.page_id == uuid.UUID(p_offline["id"]))
                )
                is None
            )

            # Trashing removes chunks; restoring re-indexes chunks
            await _push_page(
                client,
                tok,
                page_id=p_multi["id"],
                base_rev=2,
                title="Multi Section",
                content="# Part One\n\nAlpha content stays unchanged.\n\n# Part Two\n\nBeta content UPDATED.\n",
                deleted_at=_ts(datetime.now(timezone.utc)),
            )
            await _flush_queue(worker, db_session)
            chunks_after_trash = list(
                (
                    await db_session.scalars(
                        select(PageChunk).where(PageChunk.page_id == pid)
                    )
                ).all()
            )
            assert chunks_after_trash == []

            await _push_page(
                client,
                tok,
                page_id=p_multi["id"],
                base_rev=3,
                title="Multi Section",
                content="# Part One\n\nAlpha content stays unchanged.\n\n# Part Two\n\nBeta content UPDATED.\n",
                deleted_at=None,
            )
            await _flush_queue(worker, db_session)
            chunks_after_restore = list(
                (
                    await db_session.scalars(
                        select(PageChunk).where(PageChunk.page_id == pid)
                    )
                ).all()
            )
            assert len(chunks_after_restore) == 2
    finally:
        await ollama_client.aclose()


async def test_startup_dimension_mismatch_disables_semantic_without_crash(
    db_engine: AsyncEngine,
    session_factory: async_sessionmaker[AsyncSession],
    make_settings: Callable[..., Settings],
) -> None:
    cfg = make_settings(embed_dim=1024)
    fake_ollama = FakeOllamaServer(embed_dim=768)
    ollama_client = fake_ollama.make_client(cfg)
    app = create_app(cfg)
    app.state.db_engine = db_engine
    app.state.session_factory = session_factory
    app.state.ollama_client = ollama_client
    app.state.disable_background_worker = True

    records: list[logging.LogRecord] = []

    class _ListHandler(logging.Handler):
        def emit(self, record: logging.LogRecord) -> None:
            records.append(record)

    indexer_logger = logging.getLogger("notessync.indexer")
    handler = _ListHandler(level=logging.ERROR)
    indexer_logger.addHandler(handler)
    try:
        async with app.router.lifespan_context(app):
            assert app.state.semantic_enabled is False
            assert any(
                "dimension mismatch" in rec.getMessage().lower() for rec in records
            )

            async with AsyncClient(
                transport=ASGITransport(app=app), base_url="http://testserver"
            ) as client:
                tok, _ = await _register(client, "alice")
                r = await client.get(
                    "/api/v1/search?q=hello&mode=hybrid",
                    headers={"Authorization": f"Bearer {tok}"},
                )
                assert r.status_code == 200
                assert r.json()["mode"] == "keyword"
    finally:
        indexer_logger.removeHandler(handler)
        await ollama_client.aclose()


async def test_hybrid_keyword_semantic_search_cache_trash_and_isolation(
    db_engine: AsyncEngine,
    session_factory: async_sessionmaker[AsyncSession],
    db_session: AsyncSession,
    make_settings: Callable[..., Settings],
) -> None:
    cfg = make_settings()
    fake_ollama = FakeOllamaServer()
    ollama_client = fake_ollama.make_client(cfg)
    app = create_app(cfg)
    app.state.db_engine = db_engine
    app.state.session_factory = session_factory
    app.state.ollama_client = ollama_client

    worker = IndexWorker(
        engine=db_engine,
        session_factory=session_factory,
        ollama=ollama_client,
        settings=cfg,
        is_semantic_enabled=lambda: True,
        disable_semantic=lambda: None,
    )

    try:
        async with AsyncClient(
            transport=ASGITransport(app=app), base_url="http://testserver"
        ) as client:
            tok_a, _ = await _register(client, "alice")
            tok_b, _ = await _register(client, "bob")
            h_a = {"Authorization": f"Bearer {tok_a}"}
            h_b = {"Authorization": f"Bearer {tok_b}"}

            p_arch = await _push_page(
                client,
                tok_a,
                title="Architecture Guide",
                icon="🏛️",
                content="# Sync Protocol\n\nOffline clients merge revisions cleanly.\n",
            )
            p_k8s = await _push_page(
                client,
                tok_a,
                title="Cluster Runbook",
                icon="🐳",
                content="# Pods\n\nRoll out docker containers onto the cluster.\n",
            )
            p_cafe = await _push_page(
                client,
                tok_a,
                title="Café Notes",
                content="Best espresso in town is at the corner café.\n",
            )
            p_trashed = await _push_page(
                client,
                tok_a,
                title="Old Recipe",
                content="Secret garlic pasta recipe in trash.\n",
                deleted_at=_ts(datetime.now(timezone.utc)),
            )
            p_bob = await _push_page(
                client,
                tok_b,
                title="Bob Architecture Secret",
                content="Bob private sync details.\n",
            )

            await _flush_queue(worker, db_session)

            # Unaccented keyword search matches accented Café + highlights <mark>
            r_kw = await client.get("/api/v1/search?q=espresso&mode=keyword", headers=h_a)
            assert r_kw.status_code == 200
            kw_body = r_kw.json()
            assert kw_body["mode"] == "keyword"
            assert [r["page_id"] for r in kw_body["results"]] == [p_cafe["id"]]
            assert "<mark>espresso</mark>" in kw_body["results"][0]["snippet"]

            r_unacc = await client.get("/api/v1/search?q=cafe&mode=keyword", headers=h_a)
            assert [r["page_id"] for r in r_unacc.json()["results"]] == [p_cafe["id"]]

            # Typo on title found via pg_trgm
            r_typo = await client.get("/api/v1/search?q=Architecure&mode=keyword", headers=h_a)
            assert p_arch["id"] in [r["page_id"] for r in r_typo.json()["results"]]

            # Semantic search finds Cluster Runbook when querying "kubernetes" (shared topic axis)
            fake_ollama.embed_calls.clear()
            r_sem1 = await client.get("/api/v1/search?q=kubernetes&mode=semantic", headers=h_a)
            assert r_sem1.status_code == 200
            sem_body = r_sem1.json()
            assert sem_body["mode"] == "semantic"
            assert sem_body["results"][0]["page_id"] == p_k8s["id"]
            assert len(fake_ollama.embed_calls) == 1

            # Repeated query hits in-process LRU cache (no extra /api/embed call)
            r_sem2 = await client.get("/api/v1/search?q=kubernetes&mode=semantic", headers=h_a)
            assert r_sem2.status_code == 200
            assert len(fake_ollama.embed_calls) == 1

            # Hybrid search (RRF k=60): deduplicated one result per page, user isolated
            r_hyb = await client.get("/api/v1/search?q=sync&mode=hybrid", headers=h_a)
            assert r_hyb.status_code == 200
            hyb_body = r_hyb.json()
            assert hyb_body["mode"] == "hybrid"
            result_ids = [r["page_id"] for r in hyb_body["results"]]
            assert p_arch["id"] in result_ids
            assert p_bob["id"] not in result_ids
            assert len(result_ids) == len(set(result_ids))

            # Trash excluded by default, included when include_trash=true
            r_no_trash = await client.get("/api/v1/search?q=garlic&mode=hybrid", headers=h_a)
            assert r_no_trash.json()["results"] == []

            r_with_trash = await client.get(
                "/api/v1/search?q=garlic&mode=hybrid&include_trash=true", headers=h_a
            )
            assert [r["page_id"] for r in r_with_trash.json()["results"]] == [p_trashed["id"]]

            # Bob only sees Bob's pages
            r_bob = await client.get("/api/v1/search?q=sync&mode=hybrid", headers=h_b)
            assert [r["page_id"] for r in r_bob.json()["results"]] == [p_bob["id"]]
    finally:
        await ollama_client.aclose()


async def test_ai_ask_stream_transform_related_and_status(
    db_engine: AsyncEngine,
    session_factory: async_sessionmaker[AsyncSession],
    db_session: AsyncSession,
    make_settings: Callable[..., Settings],
) -> None:
    cfg = make_settings()
    fake_ollama = FakeOllamaServer()
    ollama_client = fake_ollama.make_client(cfg)
    app = create_app(cfg)
    app.state.db_engine = db_engine
    app.state.session_factory = session_factory
    app.state.ollama_client = ollama_client

    worker = IndexWorker(
        engine=db_engine,
        session_factory=session_factory,
        ollama=ollama_client,
        settings=cfg,
        is_semantic_enabled=lambda: True,
        disable_semantic=lambda: None,
    )

    try:
        async with AsyncClient(
            transport=ASGITransport(app=app), base_url="http://testserver"
        ) as client:
            tok, _ = await _register(client, "alice")
            headers = {"Authorization": f"Bearer {tok}"}

            p_root = await _push_page(
                client,
                tok,
                title="Project Alpha",
                content="# Overview\n\nAlpha deploy uses kubernetes and docker.\n",
            )
            p_child = await _push_page(
                client,
                tok,
                parent_id=p_root["id"],
                title="Alpha Sync",
                content="# Protocol\n\nSync uses merge revisions.\n",
            )
            p_unrelated = await _push_page(
                client,
                tok,
                title="Pasta Dinner",
                content="# Recipe\n\nCook garlic pasta with olive oil.\n",
            )
            p_deploy2 = await _push_page(
                client,
                tok,
                title="Staging Deploy",
                content="# Staging\n\nStaging kubernetes pods and docker compose.\n",
            )
            await _flush_queue(worker, db_session)

            # /api/v1/ai/status reports ready=true and user index counts
            st = await client.get("/api/v1/ai/status", headers=headers)
            assert st.status_code == 200
            assert st.json() == {
                "embeddings": {"model": "bge-m3", "ready": True},
                "llm": {"model": "qwen2.5:7b", "ready": True},
                "index": {"pages": 4, "chunks": 4, "pending": 0},
            }

            # /api/v1/pages/{id}/related returns nearest neighbor excluding self
            rel = await client.get(f"/api/v1/pages/{p_root['id']}/related?limit=3", headers=headers)
            assert rel.status_code == 200
            rel_ids = [r["page_id"] for r in rel.json()["results"]]
            assert p_root["id"] not in rel_ids
            assert rel_ids[0] == p_deploy2["id"]

            # /api/v1/ai/ask reorders citations into [1], [2] matching sources order
            fake_ollama.next_chat_answer = "Deploy runs on k8s [2], and sync merges [1]."
            ask_resp = await client.post(
                "/api/v1/ai/ask",
                json={"question": "How does deploy and sync work?", "page_id": p_root["id"], "limit": 5},
                headers=headers,
            )
            assert ask_resp.status_code == 200
            ask_body = ask_resp.json()
            assert ask_body["model"] == "qwen2.5:7b"
            assert "[1]" in ask_body["answer"] and "[2]" in ask_body["answer"]
            assert len(ask_body["sources"]) == 2
            # Only subtree pages (p_root and p_child), never p_unrelated or p_deploy2
            assert {s["page_id"] for s in ask_body["sources"]} <= {p_root["id"], p_child["id"]}
            # Prompt enforced low temperature and generous num_ctx
            last_chat = fake_ollama.chat_calls[-1]
            assert last_chat["options"]["temperature"] <= 0.2
            assert last_chat["options"]["num_ctx"] >= 16384

            # /api/v1/ai/ask?stream=true emits SSE delta, sources, done events
            fake_ollama.next_chat_answer = "Answer from source [1]."
            fake_ollama.stream_chunks = ["Answer ", "from source [1]."]
            sse_resp = await client.post(
                "/api/v1/ai/ask?stream=true",
                json={"question": "What does Alpha deploy use?", "page_id": p_root["id"]},
                headers=headers,
            )
            assert sse_resp.status_code == 200
            assert sse_resp.headers["content-type"].startswith("text/event-stream")
            sse_text = sse_resp.text
            assert "event: delta" in sse_text
            assert "event: sources" in sse_text
            assert "event: done" in sse_text

            # /api/v1/ai/ask when notes don't match returns plain no-answer + empty sources
            no_match = await client.post(
                "/api/v1/ai/ask",
                json={"question": "zyxwvut nonexistent rocket fuel"},
                headers=headers,
            )
            assert no_match.status_code == 200
            assert no_match.json()["sources"] == []
            assert "do not contain" in no_match.json()["answer"].lower()

            # /api/v1/ai/transform covers every action and strips outer markdown fence
            fake_ollama.next_chat_answer = "```markdown\n- [ ] Action item one\n```"
            tr_ok = await client.post(
                "/api/v1/ai/transform",
                json={
                    "action": "action_items",
                    "text": "We need to finish the release.",
                    "page_id": p_root["id"],
                },
                headers=headers,
            )
            assert tr_ok.status_code == 200
            assert tr_ok.json() == {
                "result": "- [ ] Action item one",
                "model": "qwen2.5:7b",
            }

            for action in (
                "summarize",
                "improve",
                "fix_grammar",
                "shorter",
                "longer",
                "continue",
                "action_items",
                "explain",
                "translate",
                "custom",
            ):
                fake_ollama.next_chat_answer = f"Transformed ({action})."
                tr_each = await client.post(
                    "/api/v1/ai/transform",
                    json={
                        "action": action,
                        "text": "Sample text.",
                        "instruction": "Do it concisely" if action in ("custom", "translate") else None,
                    },
                    headers=headers,
                )
                assert tr_each.status_code == 200
                assert tr_each.json()["result"] == f"Transformed ({action})."

            # custom without instruction -> 422
            tr_bad = await client.post(
                "/api/v1/ai/transform",
                json={"action": "custom", "text": "Hello"},
                headers=headers,
            )
            assert tr_bad.status_code == 422

            # Ollama down -> 503 ai_unavailable on ask, stream ask, transform
            fake_ollama.down = True
            for path in ("/api/v1/ai/ask", "/api/v1/ai/ask?stream=true"):
                r_down = await client.post(
                    path, json={"question": "deploy"}, headers=headers
                )
                assert r_down.status_code == 503
                assert r_down.json()["error"]["code"] == "ai_unavailable"
            r_tr_down = await client.post(
                "/api/v1/ai/transform",
                json={"action": "summarize", "text": "Hello"},
                headers=headers,
            )
            assert r_tr_down.status_code == 503
            assert r_tr_down.json()["error"]["code"] == "ai_unavailable"
    finally:
        await ollama_client.aclose()
