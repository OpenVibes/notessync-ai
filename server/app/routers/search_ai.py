from __future__ import annotations

import uuid
from typing import Literal

from fastapi import APIRouter, Depends, Query, Request
from fastapi.responses import StreamingResponse
from sqlalchemy.ext.asyncio import AsyncSession

from app.config import Settings
from app.db import get_session
from app.deps import get_app_settings, get_current_user
from app.models import User
from app.schemas import (
    AiStatusResponse,
    AskRequest,
    AskResponse,
    RelatedPagesResponse,
    SearchResponse,
    TransformRequest,
    TransformResponse,
)
from app.services import ai as ai_service
from app.services import search as search_service
from app.services.ollama import OllamaClient

router = APIRouter(prefix="/api/v1", tags=["search-ai"])


def _get_ollama(request: Request, settings: Settings) -> OllamaClient:
    client = getattr(request.app.state, "ollama_client", None)
    if client is not None:
        return client
    client = OllamaClient(
        base_url=settings.ollama_url,
        embed_model=settings.embed_model,
        llm_model=settings.llm_model,
        embed_dim=settings.embed_dim,
        llm_num_ctx=settings.llm_num_ctx,
        embed_timeout=settings.ollama_embed_timeout_seconds,
        llm_timeout=settings.ollama_llm_timeout_seconds,
        cache_size=settings.embed_cache_size,
    )
    request.app.state.ollama_client = client
    return client


def _is_semantic_enabled(request: Request) -> bool:
    return bool(getattr(request.app.state, "semantic_enabled", True))


def _disable_semantic_cb(request: Request):
    def _disable() -> None:
        request.app.state.semantic_enabled = False

    return _disable


@router.get("/search", response_model=SearchResponse)
async def search_notes(
    request: Request,
    q: str = Query(..., min_length=1, max_length=1000),
    mode: Literal["hybrid", "keyword", "semantic"] = Query(default="hybrid"),
    limit: int = Query(default=20, ge=1, le=100),
    include_trash: bool = Query(default=False),
    current_user: User = Depends(get_current_user),
    session: AsyncSession = Depends(get_session),
    settings: Settings = Depends(get_app_settings),
) -> SearchResponse:
    ollama = _get_ollama(request, settings)
    hits, effective_mode = await search_service.run_search(
        session,
        user_id=current_user.id,
        query=q,
        mode=mode,
        limit=limit,
        include_trash=include_trash,
        ollama=ollama,
        semantic_enabled=_is_semantic_enabled(request),
        disable_semantic=_disable_semantic_cb(request),
    )
    return search_service.hits_to_search_response(hits, effective_mode)


@router.get("/pages/{page_id}/related", response_model=RelatedPagesResponse)
async def related_pages(
    page_id: uuid.UUID,
    request: Request,
    limit: int = Query(default=5, ge=1, le=50),
    current_user: User = Depends(get_current_user),
    session: AsyncSession = Depends(get_session),
    settings: Settings = Depends(get_app_settings),
) -> RelatedPagesResponse:
    ollama = _get_ollama(request, settings)
    results = await search_service.find_related_pages(
        session,
        user_id=current_user.id,
        page_id=page_id,
        limit=limit,
        ollama=ollama,
        semantic_enabled=_is_semantic_enabled(request),
        disable_semantic=_disable_semantic_cb(request),
    )
    return RelatedPagesResponse(results=results)


@router.post("/ai/ask", response_model=AskResponse)
async def ai_ask(
    body: AskRequest,
    request: Request,
    stream: bool = Query(default=False),
    current_user: User = Depends(get_current_user),
    session: AsyncSession = Depends(get_session),
    settings: Settings = Depends(get_app_settings),
):
    ollama = _get_ollama(request, settings)
    if stream:
        event_iter = await ai_service.prepare_ask_stream(
            session,
            user_id=current_user.id,
            question=body.question,
            page_id=body.page_id,
            limit=body.limit,
            ollama=ollama,
            settings=settings,
            semantic_enabled=_is_semantic_enabled(request),
            disable_semantic=_disable_semantic_cb(request),
        )
        return StreamingResponse(
            event_iter,
            media_type="text/event-stream",
            headers={
                "Cache-Control": "no-cache",
                "X-Accel-Buffering": "no",
            },
        )

    return await ai_service.ask_notes(
        session,
        user_id=current_user.id,
        question=body.question,
        page_id=body.page_id,
        limit=body.limit,
        ollama=ollama,
        settings=settings,
        semantic_enabled=_is_semantic_enabled(request),
        disable_semantic=_disable_semantic_cb(request),
    )


@router.post("/ai/transform", response_model=TransformResponse)
async def ai_transform(
    body: TransformRequest,
    request: Request,
    current_user: User = Depends(get_current_user),
    session: AsyncSession = Depends(get_session),
    settings: Settings = Depends(get_app_settings),
) -> TransformResponse:
    ollama = _get_ollama(request, settings)
    return await ai_service.transform_text(
        session,
        user_id=current_user.id,
        action=body.action,
        text=body.text,
        instruction=body.instruction,
        page_id=body.page_id,
        ollama=ollama,
        settings=settings,
    )


@router.get("/ai/status", response_model=AiStatusResponse)
async def ai_status(
    request: Request,
    current_user: User = Depends(get_current_user),
    session: AsyncSession = Depends(get_session),
    settings: Settings = Depends(get_app_settings),
) -> AiStatusResponse:
    ollama = _get_ollama(request, settings)
    return await ai_service.get_ai_status(
        session,
        user_id=current_user.id,
        ollama=ollama,
        settings=settings,
        semantic_enabled=_is_semantic_enabled(request),
    )
