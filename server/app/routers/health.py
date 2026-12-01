from __future__ import annotations

import asyncio

import httpx
from fastapi import APIRouter, Depends, Request, Response
from sqlalchemy import text
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker

from app.config import Settings
from app.deps import get_app_settings
from app.schemas import HealthResponse

router = APIRouter(tags=["health"])


async def _check_db_and_pending(
    session_factory: async_sessionmaker[AsyncSession],
) -> tuple[bool, int]:
    try:
        async def _ping() -> int:
            async with session_factory() as session:
                await session.execute(text("SELECT 1"))
                pending = await session.scalar(
                    text("SELECT count(*) FROM index_queue")
                )
                return int(pending or 0)

        pending_count = await asyncio.wait_for(_ping(), timeout=1.0)
        return True, pending_count
    except Exception:
        return False, 0


async def _check_ollama(ollama_url: str) -> bool:
    url = f"{ollama_url.rstrip('/')}/api/tags"
    try:
        async with httpx.AsyncClient(timeout=1.0) as client:
            resp = await client.get(url)
            return resp.status_code == 200
    except Exception:
        return False


@router.get("/api/v1/health", response_model=HealthResponse)
@router.get("/health", response_model=HealthResponse, include_in_schema=False)
async def health(
    request: Request,
    response: Response,
    settings: Settings = Depends(get_app_settings),
) -> HealthResponse:
    session_factory: async_sessionmaker[AsyncSession] = request.app.state.session_factory
    (db_ok, index_pending), ollama_ok = await asyncio.gather(
        _check_db_and_pending(session_factory),
        _check_ollama(settings.ollama_url),
    )
    if not db_ok:
        response.status_code = 503
    return HealthResponse(
        status="ok" if db_ok else "error",
        version=settings.app_version,
        db=db_ok,
        ollama=ollama_ok,
        index_pending=index_pending,
    )
