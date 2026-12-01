from __future__ import annotations

import uuid

from fastapi import APIRouter, Depends, Response
from sqlalchemy.ext.asyncio import AsyncSession

from app.config import Settings
from app.db import get_session
from app.deps import get_app_settings, get_current_user
from app.models import User
from app.schemas import (
    AuthResponse,
    CreateTokenRequest,
    CreateTokenResponse,
    LoginRequest,
    LogoutRequest,
    MeResponse,
    RefreshRequest,
    RegisterRequest,
    TokenListResponse,
    UserOut,
)
from app.services import auth as auth_service

router = APIRouter(prefix="/api/v1", tags=["auth"])


@router.post("/auth/register", response_model=AuthResponse, status_code=201)
async def register(
    body: RegisterRequest,
    session: AsyncSession = Depends(get_session),
    settings: Settings = Depends(get_app_settings),
) -> AuthResponse:
    return await auth_service.register_user(
        session,
        username=body.username,
        password=body.password,
        device_name=body.device_name,
        settings=settings,
    )


@router.post("/auth/login", response_model=AuthResponse)
async def login(
    body: LoginRequest,
    session: AsyncSession = Depends(get_session),
    settings: Settings = Depends(get_app_settings),
) -> AuthResponse:
    return await auth_service.login_user(
        session,
        username=body.username,
        password=body.password,
        device_name=body.device_name,
        settings=settings,
    )


@router.post("/auth/refresh", response_model=AuthResponse)
async def refresh(
    body: RefreshRequest,
    session: AsyncSession = Depends(get_session),
    settings: Settings = Depends(get_app_settings),
) -> AuthResponse:
    return await auth_service.refresh_session(
        session,
        refresh_token=body.refresh_token,
        settings=settings,
    )


@router.post("/auth/logout", status_code=204)
async def logout(
    body: LogoutRequest,
    current_user: User = Depends(get_current_user),
    session: AsyncSession = Depends(get_session),
) -> Response:
    await auth_service.logout_session(
        session,
        user_id=current_user.id,
        refresh_token=body.refresh_token,
    )
    return Response(status_code=204)


@router.get("/me", response_model=MeResponse)
async def get_me(current_user: User = Depends(get_current_user)) -> MeResponse:
    return MeResponse(user=UserOut.model_validate(current_user))


@router.post("/tokens", response_model=CreateTokenResponse, status_code=201)
async def create_token(
    body: CreateTokenRequest,
    current_user: User = Depends(get_current_user),
    session: AsyncSession = Depends(get_session),
) -> CreateTokenResponse:
    return await auth_service.create_api_token(
        session,
        user_id=current_user.id,
        name=body.name,
    )


@router.get("/tokens", response_model=TokenListResponse)
async def list_tokens(
    current_user: User = Depends(get_current_user),
    session: AsyncSession = Depends(get_session),
) -> TokenListResponse:
    tokens = await auth_service.list_api_tokens(session, user_id=current_user.id)
    return TokenListResponse(tokens=tokens)


@router.delete("/tokens/{token_id}", status_code=204)
async def delete_token(
    token_id: uuid.UUID,
    current_user: User = Depends(get_current_user),
    session: AsyncSession = Depends(get_session),
) -> Response:
    await auth_service.delete_api_token(
        session,
        user_id=current_user.id,
        token_id=token_id,
    )
    return Response(status_code=204)
