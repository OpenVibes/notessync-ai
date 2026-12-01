from __future__ import annotations

import uuid
from collections.abc import Callable
from datetime import datetime, timezone

from httpx import AsyncClient
from sqlalchemy.ext.asyncio import AsyncSession

from app.models import IndexQueue, Page, User
from app.services.auth import hash_password


async def test_health_ok(client: AsyncClient) -> None:
    resp = await client.get("/api/v1/health")
    assert resp.status_code == 200
    body = resp.json()
    assert body["status"] == "ok"
    assert body["version"] == "0.1.0"
    assert body["db"] is True
    assert isinstance(body["ollama"], bool)
    assert body["index_pending"] == 0


async def test_health_alias_unreachable_ollama_and_pending_count(
    make_client: Callable[..., AsyncClient],
    db_session: AsyncSession,
) -> None:
    now = datetime.now(timezone.utc)
    uid = uuid.uuid4()
    pid = uuid.uuid4()
    async with db_session.begin():
        db_session.add(
            User(
                id=uid,
                username="healthuser",
                password_hash=hash_password("password123"),
                created_at=now,
            )
        )
        await db_session.flush()
        db_session.add(
            Page(
                id=pid,
                user_id=uid,
                parent_id=None,
                title="Queued",
                icon=None,
                content="pending",
                sort_order=1024.0,
                is_favorite=False,
                created_at=now,
                updated_at=now,
                deleted_at=None,
                purged=False,
                rev=1,
                seq=1,
            )
        )
        await db_session.flush()
        db_session.add(IndexQueue(page_id=pid, user_id=uid, enqueued_at=now))

    async with make_client(ollama_url="http://127.0.0.1:59999") as c:
        resp = await c.get("/health")
        assert resp.status_code == 200
        body = resp.json()
        assert body == {
            "status": "ok",
            "version": "0.1.0",
            "db": True,
            "ollama": False,
            "index_pending": 1,
        }
