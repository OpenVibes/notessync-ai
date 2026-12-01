from __future__ import annotations

from fastapi import APIRouter, Depends, Query
from sqlalchemy.ext.asyncio import AsyncSession

from app.db import get_session
from app.deps import get_current_user
from app.models import User
from app.schemas import SyncPullResponse, SyncPushRequest, SyncPushResponse
from app.services import pages as pages_service

router = APIRouter(prefix="/api/v1/sync", tags=["sync"])


@router.post("/push", response_model=SyncPushResponse)
async def sync_push(
    body: SyncPushRequest,
    current_user: User = Depends(get_current_user),
    session: AsyncSession = Depends(get_session),
) -> SyncPushResponse:
    return await pages_service.push_changes(
        session,
        user_id=current_user.id,
        device_id=body.device_id,
        changes=body.changes,
    )


@router.get("/pull", response_model=SyncPullResponse)
async def sync_pull(
    since: int = Query(default=0, ge=0),
    limit: int = Query(default=500, ge=1, le=500),
    current_user: User = Depends(get_current_user),
    session: AsyncSession = Depends(get_session),
) -> SyncPullResponse:
    return await pages_service.pull_pages(
        session,
        user_id=current_user.id,
        since=since,
        limit=limit,
    )
