from __future__ import annotations

import asyncio
import os
from collections.abc import AsyncIterator, Callable
from pathlib import Path
from typing import Any

import pytest
import pytest_asyncio
from alembic import command
from alembic.config import Config
from httpx import ASGITransport, AsyncClient
from sqlalchemy import text
from sqlalchemy.engine import make_url
from sqlalchemy.ext.asyncio import AsyncEngine, AsyncSession, async_sessionmaker, create_async_engine

from app.config import Settings, get_settings
from app.db import create_session_factory
from app.main import create_app

SERVER_DIR = Path(__file__).resolve().parent.parent


def _test_database_urls() -> tuple[str, str]:
    base_url = os.environ.get("DATABASE_URL") or get_settings().database_url
    url = make_url(base_url)
    admin_url = url.set(database="postgres").render_as_string(hide_password=False)
    test_url = url.set(database="notessync_test").render_as_string(hide_password=False)
    return admin_url, test_url


async def _prepare_test_database(admin_url: str, test_url: str) -> None:
    admin_engine = create_async_engine(admin_url, isolation_level="AUTOCOMMIT")
    try:
        async with admin_engine.connect() as conn:
            exists_res = await conn.execute(
                text("SELECT 1 FROM pg_database WHERE datname = 'notessync_test'")
            )
            if exists_res.scalar() is None:
                await conn.execute(text("CREATE DATABASE notessync_test"))
    finally:
        await admin_engine.dispose()

    mig_engine = create_async_engine(test_url)
    try:
        async with mig_engine.begin() as conn:
            await conn.execute(text("DROP SCHEMA IF EXISTS public CASCADE"))
            await conn.execute(text("CREATE SCHEMA public"))
            alembic_cfg = Config(str(SERVER_DIR / "alembic.ini"))
            alembic_cfg.set_main_option("script_location", str(SERVER_DIR / "alembic"))
            alembic_cfg.set_main_option("sqlalchemy.url", test_url)

            def _run_upgrade(sync_conn: Any) -> None:
                alembic_cfg.attributes["connection"] = sync_conn
                command.upgrade(alembic_cfg, "head")

            await conn.run_sync(_run_upgrade)
    finally:
        await mig_engine.dispose()


@pytest.fixture(scope="session")
def test_db_url() -> str:
    admin_url, test_url = _test_database_urls()
    asyncio.run(_prepare_test_database(admin_url, test_url))
    return test_url


@pytest_asyncio.fixture
async def db_engine(test_db_url: str) -> AsyncIterator[AsyncEngine]:
    engine = create_async_engine(test_db_url, pool_pre_ping=True)
    async with engine.begin() as conn:
        await conn.execute(
            text("TRUNCATE TABLE users, login_rate_limits RESTART IDENTITY CASCADE")
        )
        await conn.execute(text("ALTER SEQUENCE page_seq RESTART WITH 1"))
    try:
        yield engine
    finally:
        await engine.dispose()


@pytest.fixture
def session_factory(db_engine: AsyncEngine) -> async_sessionmaker[AsyncSession]:
    return create_session_factory(db_engine)


@pytest_asyncio.fixture
async def db_session(
    session_factory: async_sessionmaker[AsyncSession],
) -> AsyncIterator[AsyncSession]:
    async with session_factory() as session:
        yield session


@pytest.fixture
def make_settings(test_db_url: str) -> Callable[..., Settings]:
    base = get_settings()

    def _factory(**overrides: Any) -> Settings:
        data = {
            "database_url": test_db_url,
            "jwt_secret": "test-jwt-secret-key-with-at-least-32-bytes-0001",
            "allow_registration": True,
            "access_token_ttl": 3600,
            "refresh_token_ttl_days": 90,
            "ollama_url": base.ollama_url,
            "embed_model": base.embed_model,
            "llm_model": base.llm_model,
            "port": 8800,
            "log_level": "WARNING",
        }
        data.update(overrides)
        return Settings(**data)

    return _factory


@pytest_asyncio.fixture
async def make_client(
    db_engine: AsyncEngine,
    session_factory: async_sessionmaker[AsyncSession],
    make_settings: Callable[..., Settings],
) -> AsyncIterator[Callable[..., AsyncClient]]:
    clients: list[AsyncClient] = []

    def _factory(**settings_overrides: Any) -> AsyncClient:
        cfg = make_settings(**settings_overrides)
        app = create_app(cfg)
        app.state.db_engine = db_engine
        app.state.session_factory = session_factory
        client = AsyncClient(
            transport=ASGITransport(app=app),
            base_url="http://testserver",
        )
        clients.append(client)
        return client

    try:
        yield _factory
    finally:
        for c in clients:
            await c.aclose()


@pytest_asyncio.fixture
async def client(make_client: Callable[..., AsyncClient]) -> AsyncIterator[AsyncClient]:
    async with make_client() as c:
        yield c
