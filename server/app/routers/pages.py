from __future__ import annotations

import uuid

from fastapi import APIRouter, Depends, Query
from sqlalchemy.ext.asyncio import AsyncSession

from app.db import get_session
from app.deps import get_current_user
from app.errors import AppError
from app.models import User
from app.schemas import PageDetailResponse, PageListResponse
from app.services import pages as pages_service

router = APIRouter(prefix="/api/v1/pages", tags=["pages"])


def _parse_parent_id(parent_id: str | None) -> uuid.UUID | None:
    if parent_id is None or parent_id == "" or parent_id == "root":
        return None
    try:
        return uuid.UUID(parent_id)
    except ValueError as exc:
        raise AppError(
            422,
            "invalid_request",
            "parent_id must be 'root' or a valid UUID.",
        ) from exc


@router.get("", response_model=PageListResponse)
async def list_pages(
    parent_id: str | None = Query(default=None),
    include_trash: bool = Query(default=False),
    current_user: User = Depends(get_current_user),
    session: AsyncSession = Depends(get_session),
) -> PageListResponse:
    parsed_parent = _parse_parent_id(parent_id)
    pages = await pages_service.list_pages(
        session,
        user_id=current_user.id,
        parent_id=parsed_parent,
        include_trash=include_trash,
    )
    return PageListResponse(pages=pages)


@router.get("/{page_id}", response_model=PageDetailResponse)
async def get_page(
    page_id: uuid.UUID,
    current_user: User = Depends(get_current_user),
    session: AsyncSession = Depends(get_session),
) -> PageDetailResponse:
    page = await pages_service.get_page(
        session,
        user_id=current_user.id,
        page_id=page_id,
    )
    return PageDetailResponse(page=page)
