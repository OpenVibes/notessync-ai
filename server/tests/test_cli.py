from __future__ import annotations

import asyncio
import io
import uuid
from datetime import datetime, timezone

import pytest
from sqlalchemy import func, select
from sqlalchemy.ext.asyncio import AsyncEngine, create_async_engine

from app.cli import main as cli_main
from app.config import get_settings
from app.db import create_session_factory
from app.models import ApiToken, IndexQueue, Page, PageChunk, User
from app.services.auth import hash_password, verify_password


def test_cli_create_user_token_and_reindex(
    test_db_url: str,
    db_engine: AsyncEngine,
    monkeypatch: pytest.MonkeyPatch,
    capsys: pytest.CaptureFixture[str],
) -> None:
    monkeypatch.setenv("DATABASE_URL", test_db_url)
    get_settings.cache_clear()
    try:
        monkeypatch.setattr("sys.stdin", io.StringIO("cli-secret-pw\n"))
        rc = cli_main(["create-user", "CliUser", "--password-stdin"])
        assert rc == 0
        out = capsys.readouterr().out
        assert "Created user 'cliuser'" in out

        monkeypatch.setattr("sys.stdin", io.StringIO("cli-secret-pw\n"))
        rc_dup = cli_main(["create-user", "cliuser", "--password-stdin"])
        assert rc_dup == 1
        capsys.readouterr()

        rc_tok = cli_main(["create-token", "cliuser", "MCP Agent"])
        assert rc_tok == 0
        tok_out = capsys.readouterr().out
        assert "Token (shown once): nsk_" in tok_out

        rc_rx = cli_main(["reindex"])
        assert rc_rx == 0
        assert "Enqueued 0 page(s)" in capsys.readouterr().out
    finally:
        get_settings.cache_clear()


def test_cli_reindex_enqueues_unindexed_and_all(
    test_db_url: str,
    db_engine: AsyncEngine,
    monkeypatch: pytest.MonkeyPatch,
    capsys: pytest.CaptureFixture[str],
) -> None:
    now = datetime.now(timezone.utc)
    uid = uuid.uuid4()
    p_indexed = uuid.uuid4()
    p_unindexed = uuid.uuid4()
    p_purged = uuid.uuid4()

    async def _seed_and_check() -> None:
        engine = create_async_engine(test_db_url)
        factory = create_session_factory(engine)
        try:
            async with factory() as session:
                async with session.begin():
                    session.add(
                        User(
                            id=uid,
                            username="rxuser",
                            password_hash=hash_password("password123"),
                            created_at=now,
                        )
                    )
                    await session.flush()
                    session.add_all(
                        [
                            Page(
                                id=p_indexed,
                                user_id=uid,
                                parent_id=None,
                                title="Indexed",
                                icon=None,
                                content="text",
                                sort_order=1024.0,
                                is_favorite=False,
                                created_at=now,
                                updated_at=now,
                                deleted_at=None,
                                purged=False,
                                rev=1,
                                seq=1,
                            ),
                            Page(
                                id=p_unindexed,
                                user_id=uid,
                                parent_id=None,
                                title="Unindexed",
                                icon=None,
                                content="text",
                                sort_order=2048.0,
                                is_favorite=False,
                                created_at=now,
                                updated_at=now,
                                deleted_at=None,
                                purged=False,
                                rev=1,
                                seq=2,
                            ),
                            Page(
                                id=p_purged,
                                user_id=uid,
                                parent_id=None,
                                title="",
                                icon=None,
                                content="",
                                sort_order=3072.0,
                                is_favorite=False,
                                created_at=now,
                                updated_at=now,
                                deleted_at=now,
                                purged=True,
                                rev=2,
                                seq=3,
                            ),
                        ]
                    )
                    await session.flush()
                    session.add(
                        PageChunk(
                            id=uuid.uuid4(),
                            page_id=p_indexed,
                            user_id=uid,
                            chunk_index=0,
                            heading_path=[],
                            text="text",
                            char_start=0,
                            char_end=4,
                            tsv=func.to_tsvector("simple", "text"),
                            embedding=None,
                            content_hash="abc",
                            created_at=now,
                        )
                    )

            async with factory() as session:
                user_row = await session.scalar(select(User).where(User.id == uid))
                assert user_row is not None
                assert verify_password("password123", user_row.password_hash)
                toks = list((await session.scalars(select(ApiToken))).all())
                assert toks == []
        finally:
            await engine.dispose()

    async def _read_queue() -> set[uuid.UUID]:
        engine = create_async_engine(test_db_url)
        factory = create_session_factory(engine)
        try:
            async with factory() as session:
                return set((await session.scalars(select(IndexQueue.page_id))).all())
        finally:
            await engine.dispose()

    asyncio.run(_seed_and_check())

    monkeypatch.setenv("DATABASE_URL", test_db_url)
    get_settings.cache_clear()
    try:
        assert cli_main(["reindex"]) == 0
        assert "Enqueued 1 page(s)" in capsys.readouterr().out
        assert asyncio.run(_read_queue()) == {p_unindexed}

        assert cli_main(["reindex", "--all"]) == 0
        assert "Enqueued 2 page(s)" in capsys.readouterr().out
        assert asyncio.run(_read_queue()) == {p_indexed, p_unindexed}
    finally:
        get_settings.cache_clear()
