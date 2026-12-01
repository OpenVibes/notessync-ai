from __future__ import annotations

from fastapi import Depends, Request
from sqlalchemy import select, update
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker

from app.config import Settings, get_settings
from app.errors import AppError
from app.models import ApiToken, User
from app.schemas import now_utc_ms
from app.services.auth import decode_access_token, hash_token


def get_app_settings(request: Request) -> Settings:
    settings = getattr(request.app.state, "settings", None)
    if settings is not None:
        return settings
    return get_settings()


async def authenticate_bearer_header(
    auth_header: str | None,
    *,
    session_factory: async_sessionmaker[AsyncSession],
    settings: Settings,
) -> User:
    if not auth_header:
        raise AppError(401, "unauthorized", "Missing authentication token.")

    parts = auth_header.split(None, 1)
    if len(parts) != 2 or parts[0].lower() != "bearer":
        raise AppError(401, "unauthorized", "Invalid Authorization header.")

    token = parts[1].strip()
    if not token:
        raise AppError(401, "unauthorized", "Missing authentication token.")

    if token.startswith("nsk_"):
        token_hash = hash_token(token)
        async with session_factory() as auth_session:
            async with auth_session.begin():
                row = (
                    await auth_session.execute(
                        select(ApiToken.id, User)
                        .join(User, User.id == ApiToken.user_id)
                        .where(ApiToken.token_hash == token_hash)
                    )
                ).first()
                if row is None:
                    raise AppError(401, "unauthorized", "Invalid API token.")
                token_id, user = row
                await auth_session.execute(
                    update(ApiToken)
                    .where(ApiToken.id == token_id)
                    .values(last_used_at=now_utc_ms())
                )
        return user

    user_id = decode_access_token(token, settings)
    async with session_factory() as auth_session:
        user = await auth_session.scalar(select(User).where(User.id == user_id))
        if user is None:
            raise AppError(401, "unauthorized", "Invalid authentication token.")
    return user


async def get_current_user(
    request: Request,
    settings: Settings = Depends(get_app_settings),
) -> User:
    user = await authenticate_bearer_header(
        request.headers.get("Authorization"),
        session_factory=request.app.state.session_factory,
        settings=settings,
    )
    request.state.user_id = str(user.id)
    return user
