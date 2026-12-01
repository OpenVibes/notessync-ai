from __future__ import annotations

import base64
import hashlib
import secrets
import uuid
from datetime import datetime, timedelta, timezone

import jwt
from argon2 import PasswordHasher
from argon2.exceptions import InvalidHashError, VerificationError, VerifyMismatchError
from sqlalchemy import delete, exists, select, text, update
from sqlalchemy.exc import IntegrityError
from sqlalchemy.ext.asyncio import AsyncSession

from app.config import Settings
from app.errors import AppError
from app.models import ApiToken, LoginRateLimit, RefreshToken, User
from app.schemas import (
    ApiTokenOut,
    AuthResponse,
    CreateTokenResponse,
    UserOut,
    now_utc_ms,
)

RATE_LIMIT_WINDOW = timedelta(minutes=15)
RATE_LIMIT_MAX_FAILURES = 5

_password_hasher = PasswordHasher()
# Precomputed dummy hash to equalize timing when login username does not exist.
_DUMMY_PASSWORD_HASH = _password_hasher.hash("dummy-timing-equalization-secret")


def hash_password(password: str) -> str:
    return _password_hasher.hash(password)


def verify_password(password: str, password_hash: str) -> bool:
    try:
        return _password_hasher.verify(password_hash, password)
    except (VerifyMismatchError, VerificationError, InvalidHashError):
        return False


def hash_token(raw_token: str) -> str:
    return hashlib.sha256(raw_token.encode("utf-8")).hexdigest()


def generate_refresh_token() -> str:
    return secrets.token_urlsafe(48)


def generate_api_token() -> str:
    raw = base64.urlsafe_b64encode(secrets.token_bytes(32)).rstrip(b"=").decode("ascii")
    return f"nsk_{raw}"


def create_access_token(
    user_id: uuid.UUID,
    settings: Settings,
    now: datetime | None = None,
) -> str:
    current = now or datetime.now(timezone.utc)
    iat = int(current.timestamp())
    exp = iat + settings.access_token_ttl
    payload = {
        "sub": str(user_id),
        "iat": iat,
        "exp": exp,
        "jti": str(uuid.uuid4()),
    }
    return jwt.encode(payload, settings.jwt_secret, algorithm="HS256")


def decode_access_token(token: str, settings: Settings) -> uuid.UUID:
    try:
        payload = jwt.decode(
            token,
            settings.jwt_secret,
            algorithms=["HS256"],
            options={"require": ["sub", "exp", "iat", "jti"]},
        )
    except jwt.ExpiredSignatureError as exc:
        raise AppError(401, "token_expired", "Access token has expired.") from exc
    except jwt.InvalidTokenError as exc:
        raise AppError(401, "unauthorized", "Invalid authentication token.") from exc

    sub = payload.get("sub")
    if not isinstance(sub, str):
        raise AppError(401, "unauthorized", "Invalid authentication token.")
    try:
        return uuid.UUID(sub)
    except ValueError as exc:
        raise AppError(401, "unauthorized", "Invalid authentication token.") from exc


async def _issue_auth_response(
    session: AsyncSession,
    user: User,
    device_name: str,
    settings: Settings,
    *,
    family_id: uuid.UUID | None = None,
    now: datetime | None = None,
) -> tuple[AuthResponse, RefreshToken]:
    current = now or now_utc_ms()
    raw_refresh = generate_refresh_token()
    refresh_row = RefreshToken(
        id=uuid.uuid4(),
        user_id=user.id,
        family_id=family_id or uuid.uuid4(),
        device_name=device_name,
        token_hash=hash_token(raw_refresh),
        created_at=current,
        expires_at=current + timedelta(days=settings.refresh_token_ttl_days),
    )
    session.add(refresh_row)
    await session.flush()

    access_token = create_access_token(user.id, settings, now=current)
    response = AuthResponse(
        user=UserOut.model_validate(user),
        access_token=access_token,
        refresh_token=raw_refresh,
        expires_in=settings.access_token_ttl,
    )
    return response, refresh_row


async def register_user(
    session: AsyncSession,
    *,
    username: str,
    password: str,
    device_name: str,
    settings: Settings,
) -> AuthResponse:
    now = now_utc_ms()

    async with session.begin():
        if not settings.allow_registration:
            # Serialize first-user check so two concurrent signups cannot both pass.
            await session.execute(text("SELECT pg_advisory_xact_lock(1001)"))
            has_users = await session.scalar(select(exists().select_from(User)))
            if has_users:
                raise AppError(403, "registration_closed", "Registration is closed.")

        existing_user = await session.scalar(
            select(User.id).where(User.username == username)
        )
        if existing_user is not None:
            raise AppError(409, "conflict", "Username is already taken.")

        user = User(
            id=uuid.uuid4(),
            username=username,
            password_hash=hash_password(password),
            created_at=now,
        )
        session.add(user)
        try:
            await session.flush()
        except IntegrityError as exc:
            raise AppError(409, "conflict", "Username is already taken.") from exc

        auth_resp, _ = await _issue_auth_response(
            session, user, device_name, settings, now=now
        )
        return auth_resp


async def _check_rate_limit(
    session: AsyncSession, username: str, now: datetime
) -> None:
    row = await session.scalar(
        select(LoginRateLimit)
        .where(LoginRateLimit.username == username)
        .with_for_update()
    )
    if row is not None and row.locked_until is not None and row.locked_until > now:
        retry_after = max(1, int((row.locked_until - now).total_seconds()))
        raise AppError(
            429,
            "rate_limited",
            "Too many failed login attempts. Try again later.",
            headers={"Retry-After": str(retry_after)},
        )


async def _record_login_failure(
    session: AsyncSession, username: str, now: datetime
) -> None:
    cutoff = now - RATE_LIMIT_WINDOW
    row = await session.scalar(
        select(LoginRateLimit)
        .where(LoginRateLimit.username == username)
        .with_for_update()
    )
    if row is None:
        row = LoginRateLimit(
            username=username,
            failure_timestamps=[now],
            locked_until=None,
            updated_at=now,
        )
        session.add(row)
        return

    recent = [ts for ts in (row.failure_timestamps or []) if ts > cutoff]
    recent.append(now)
    if len(recent) >= RATE_LIMIT_MAX_FAILURES:
        row.failure_timestamps = []
        row.locked_until = now + RATE_LIMIT_WINDOW
    else:
        row.failure_timestamps = recent
        if row.locked_until is not None and row.locked_until <= now:
            row.locked_until = None
    row.updated_at = now


async def login_user(
    session: AsyncSession,
    *,
    username: str,
    password: str,
    device_name: str,
    settings: Settings,
) -> AuthResponse:
    now = now_utc_ms()

    async with session.begin():
        await _check_rate_limit(session, username, now)

        user = await session.scalar(select(User).where(User.username == username))
        if user is None:
            verify_password(password, _DUMMY_PASSWORD_HASH)
            await _record_login_failure(session, username, now)
            # Commit failure counter before raising 401.
            await session.commit()
            raise AppError(401, "invalid_credentials", "Wrong username or password.")

        if not verify_password(password, user.password_hash):
            await _record_login_failure(session, username, now)
            await session.commit()
            raise AppError(401, "invalid_credentials", "Wrong username or password.")

        await session.execute(
            delete(LoginRateLimit).where(LoginRateLimit.username == username)
        )
        auth_resp, _ = await _issue_auth_response(
            session, user, device_name, settings, now=now
        )
        return auth_resp


async def refresh_session(
    session: AsyncSession,
    *,
    refresh_token: str,
    settings: Settings,
) -> AuthResponse:
    now = now_utc_ms()
    token_hash = hash_token(refresh_token)

    async with session.begin():
        row = await session.scalar(
            select(RefreshToken)
            .where(RefreshToken.token_hash == token_hash)
            .with_for_update()
        )
        if row is None:
            raise AppError(401, "unauthorized", "Invalid refresh token.")

        user = await session.scalar(select(User).where(User.id == row.user_id))
        if user is None:
            raise AppError(401, "unauthorized", "Invalid refresh token.")

        if row.used_at is not None:
            # Reuse of a rotated token compromises the chain: revoke all tokens in this device family.
            await session.execute(
                update(RefreshToken)
                .where(
                    RefreshToken.family_id == row.family_id,
                    RefreshToken.revoked_at.is_(None),
                )
                .values(revoked_at=now)
            )
            await session.commit()
            raise AppError(401, "unauthorized", "Refresh token has already been used.")

        if row.revoked_at is not None or row.expires_at <= now:
            raise AppError(401, "unauthorized", "Refresh token is expired or revoked.")

        auth_resp, new_row = await _issue_auth_response(
            session,
            user,
            row.device_name,
            settings,
            family_id=row.family_id,
            now=now,
        )
        row.used_at = now
        row.revoked_at = now
        row.replaced_by_id = new_row.id
        return auth_resp


async def logout_session(
    session: AsyncSession,
    *,
    user_id: uuid.UUID,
    refresh_token: str,
) -> None:
    now = now_utc_ms()
    token_hash = hash_token(refresh_token)

    async with session.begin():
        row = await session.scalar(
            select(RefreshToken)
            .where(
                RefreshToken.token_hash == token_hash,
                RefreshToken.user_id == user_id,
            )
            .with_for_update()
        )
        if row is not None:
            await session.execute(
                update(RefreshToken)
                .where(
                    RefreshToken.family_id == row.family_id,
                    RefreshToken.revoked_at.is_(None),
                )
                .values(revoked_at=now)
            )


async def create_api_token(
    session: AsyncSession,
    *,
    user_id: uuid.UUID,
    name: str,
) -> CreateTokenResponse:
    now = now_utc_ms()
    raw_token = generate_api_token()
    token_row = ApiToken(
        id=uuid.uuid4(),
        user_id=user_id,
        name=name,
        token_hash=hash_token(raw_token),
        created_at=now,
        last_used_at=None,
    )
    async with session.begin():
        session.add(token_row)
    return CreateTokenResponse(
        id=token_row.id,
        name=token_row.name,
        token=raw_token,
        created_at=token_row.created_at,
    )


async def list_api_tokens(
    session: AsyncSession,
    *,
    user_id: uuid.UUID,
) -> list[ApiTokenOut]:
    rows = await session.scalars(
        select(ApiToken)
        .where(ApiToken.user_id == user_id)
        .order_by(ApiToken.created_at.desc(), ApiToken.id.desc())
    )
    return [ApiTokenOut.model_validate(r) for r in rows]


async def delete_api_token(
    session: AsyncSession,
    *,
    user_id: uuid.UUID,
    token_id: uuid.UUID,
) -> None:
    async with session.begin():
        result = await session.execute(
            delete(ApiToken).where(
                ApiToken.id == token_id,
                ApiToken.user_id == user_id,
            )
        )
        if result.rowcount == 0:
            raise AppError(404, "not_found", "API token not found.")
