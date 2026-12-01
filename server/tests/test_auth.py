from __future__ import annotations

import hashlib
import uuid
from collections.abc import Callable
from datetime import datetime, timedelta, timezone

import jwt
from httpx import AsyncClient
from sqlalchemy import delete, select, update
from sqlalchemy.ext.asyncio import AsyncSession

from app.models import ApiToken, LoginRateLimit, User


async def test_registration_toggle_and_first_user_exception(
    make_client: Callable[..., AsyncClient],
) -> None:
    async with make_client(allow_registration=False) as c:
        # First user allowed even when ALLOW_REGISTRATION=false
        r1 = await c.post(
            "/api/v1/auth/register",
            json={
                "username": "Alice.Dev",
                "password": "password123",
                "device_name": "MacBook",
            },
        )
        assert r1.status_code == 201
        b1 = r1.json()
        assert b1["user"]["username"] == "alice.dev"
        assert b1["user"]["created_at"].endswith("Z")
        assert b1["expires_in"] == 3600
        assert b1["access_token"]
        assert b1["refresh_token"]

        # Second user rejected with 403 registration_closed
        r2 = await c.post(
            "/api/v1/auth/register",
            json={
                "username": "bob",
                "password": "password123",
                "device_name": "Pixel",
            },
        )
        assert r2.status_code == 403
        assert r2.json()["error"]["code"] == "registration_closed"

    # When ALLOW_REGISTRATION=true, second user succeeds, duplicate conflicts
    async with make_client(allow_registration=True) as c2:
        r3 = await c2.post(
            "/api/v1/auth/register",
            json={"username": "bob", "password": "password123", "device_name": "Pixel"},
        )
        assert r3.status_code == 201

        r4 = await c2.post(
            "/api/v1/auth/register",
            json={"username": "BOB", "password": "password123", "device_name": "Pixel"},
        )
        assert r4.status_code == 409
        assert r4.json()["error"]["code"] == "conflict"


async def test_login_invalid_credentials_and_rate_limit(
    client: AsyncClient,
    db_session: AsyncSession,
) -> None:
    await client.post(
        "/api/v1/auth/register",
        json={"username": "alice", "password": "correct-password", "device_name": "Mac"},
    )

    # Wrong password vs nonexistent username give identical message
    r_bad_pw = await client.post(
        "/api/v1/auth/login",
        json={"username": "alice", "password": "wrong-password", "device_name": "Mac"},
    )
    r_no_user = await client.post(
        "/api/v1/auth/login",
        json={"username": "nobody", "password": "wrong-password", "device_name": "Mac"},
    )
    assert r_bad_pw.status_code == 401
    assert r_no_user.status_code == 401
    assert r_bad_pw.json() == r_no_user.json()
    assert r_bad_pw.json()["error"]["code"] == "invalid_credentials"

    # 4 more failures for 'alice' (5 total within 15 min)
    for _ in range(4):
        r = await client.post(
            "/api/v1/auth/login",
            json={"username": "Alice", "password": "wrong", "device_name": "Mac"},
        )
        assert r.status_code == 401

    # 6th attempt is rate-limited even with the RIGHT password
    r_locked = await client.post(
        "/api/v1/auth/login",
        json={"username": "alice", "password": "correct-password", "device_name": "Mac"},
    )
    assert r_locked.status_code == 429
    assert r_locked.json()["error"]["code"] == "rate_limited"
    assert "Retry-After" in r_locked.headers

    # Simulate 15 minutes passing
    await db_session.execute(
        update(LoginRateLimit)
        .where(LoginRateLimit.username == "alice")
        .values(locked_until=datetime.now(timezone.utc) - timedelta(seconds=1))
    )
    await db_session.commit()

    r_ok = await client.post(
        "/api/v1/auth/login",
        json={"username": "alice", "password": "correct-password", "device_name": "Mac"},
    )
    assert r_ok.status_code == 200
    assert r_ok.json()["access_token"]


async def test_refresh_token_rotation_and_reuse_revokes_chain(
    client: AsyncClient,
) -> None:
    reg = await client.post(
        "/api/v1/auth/register",
        json={"username": "alice", "password": "password123", "device_name": "MacBook"},
    )
    rt1_mac = reg.json()["refresh_token"]

    # Separate device login has its own chain
    login_pixel = await client.post(
        "/api/v1/auth/login",
        json={"username": "alice", "password": "password123", "device_name": "Pixel"},
    )
    rt1_pixel = login_pixel.json()["refresh_token"]

    # Rotate Mac token: rt1_mac -> rt2_mac
    ref1 = await client.post("/api/v1/auth/refresh", json={"refresh_token": rt1_mac})
    assert ref1.status_code == 200
    rt2_mac = ref1.json()["refresh_token"]
    assert rt2_mac != rt1_mac

    # Reuse old rt1_mac -> 401 unauthorized AND revokes rt2_mac
    reuse = await client.post("/api/v1/auth/refresh", json={"refresh_token": rt1_mac})
    assert reuse.status_code == 401
    assert reuse.json()["error"]["code"] == "unauthorized"

    revoked_new = await client.post("/api/v1/auth/refresh", json={"refresh_token": rt2_mac})
    assert revoked_new.status_code == 401
    assert revoked_new.json()["error"]["code"] == "unauthorized"

    # Pixel's independent chain is unaffected
    pixel_ref = await client.post("/api/v1/auth/refresh", json={"refresh_token": rt1_pixel})
    assert pixel_ref.status_code == 200


async def test_logout_revokes_session_and_requires_auth(client: AsyncClient) -> None:
    reg = await client.post(
        "/api/v1/auth/register",
        json={"username": "alice", "password": "password123", "device_name": "MacBook"},
    )
    at = reg.json()["access_token"]
    rt = reg.json()["refresh_token"]

    # Missing auth on logout -> 401
    no_auth = await client.post("/api/v1/auth/logout", json={"refresh_token": rt})
    assert no_auth.status_code == 401
    assert no_auth.json()["error"]["code"] == "unauthorized"

    out = await client.post(
        "/api/v1/auth/logout",
        json={"refresh_token": rt},
        headers={"Authorization": f"Bearer {at}"},
    )
    assert out.status_code == 204

    after_logout = await client.post("/api/v1/auth/refresh", json={"refresh_token": rt})
    assert after_logout.status_code == 401
    assert after_logout.json()["error"]["code"] == "unauthorized"


async def test_jwt_claims_expiry_and_deleted_user(
    make_client: Callable[..., AsyncClient],
    db_session: AsyncSession,
) -> None:
    secret = "test-jwt-secret-key-with-at-least-32-bytes-0001"
    async with make_client(jwt_secret=secret) as c:
        reg = await c.post(
            "/api/v1/auth/register",
            json={"username": "alice", "password": "password123", "device_name": "Mac"},
        )
        token = reg.json()["access_token"]
        user_id = reg.json()["user"]["id"]

        claims = jwt.decode(token, secret, algorithms=["HS256"])
        assert claims["sub"] == user_id
        assert "exp" in claims
        assert "iat" in claims
        assert "jti" in claims

        me = await c.get("/api/v1/me", headers={"Authorization": f"Bearer {token}"})
        assert me.status_code == 200
        assert me.json()["user"]["username"] == "alice"

        # Expired JWT -> 401 token_expired
        now_ts = int(datetime.now(timezone.utc).timestamp())
        expired_token = jwt.encode(
            {
                "sub": user_id,
                "iat": now_ts - 7200,
                "exp": now_ts - 10,
                "jti": str(uuid.uuid4()),
            },
            secret,
            algorithm="HS256",
        )
        exp_resp = await c.get(
            "/api/v1/me", headers={"Authorization": f"Bearer {expired_token}"}
        )
        assert exp_resp.status_code == 401
        assert exp_resp.json()["error"]["code"] == "token_expired"

        # Deleted user's otherwise valid JWT stops working
        await db_session.execute(delete(User).where(User.id == uuid.UUID(user_id)))
        await db_session.commit()

        deleted_resp = await c.get(
            "/api/v1/me", headers={"Authorization": f"Bearer {token}"}
        )
        assert deleted_resp.status_code == 401
        assert deleted_resp.json()["error"]["code"] == "unauthorized"


async def test_personal_api_tokens(
    client: AsyncClient,
    db_session: AsyncSession,
) -> None:
    r1 = await client.post(
        "/api/v1/auth/register",
        json={"username": "alice", "password": "password123", "device_name": "Mac"},
    )
    at_alice = r1.json()["access_token"]

    r2 = await client.post(
        "/api/v1/auth/register",
        json={"username": "bob", "password": "password123", "device_name": "Mac"},
    )
    at_bob = r2.json()["access_token"]

    created = await client.post(
        "/api/v1/tokens",
        json={"name": "Claude on Mac"},
        headers={"Authorization": f"Bearer {at_alice}"},
    )
    assert created.status_code == 201
    tok_data = created.json()
    raw_token = tok_data["token"]
    assert raw_token.startswith("nsk_")
    assert len(raw_token) == 4 + 43  # nsk_ + base64url(32 bytes) without padding

    # Verify stored as SHA-256 hash
    stored = await db_session.scalar(
        select(ApiToken).where(ApiToken.id == uuid.UUID(tok_data["id"]))
    )
    assert stored is not None
    assert stored.token_hash == hashlib.sha256(raw_token.encode("utf-8")).hexdigest()
    assert stored.last_used_at is None

    # Use personal API token on /api/v1/me
    me = await client.get("/api/v1/me", headers={"Authorization": f"Bearer {raw_token}"})
    assert me.status_code == 200
    assert me.json()["user"]["username"] == "alice"

    listed = await client.get(
        "/api/v1/tokens", headers={"Authorization": f"Bearer {at_alice}"}
    )
    assert listed.status_code == 200
    tokens = listed.json()["tokens"]
    assert len(tokens) == 1
    assert "token" not in tokens[0]
    assert tokens[0]["last_used_at"] is not None

    # Bob cannot delete Alice's token
    bob_del = await client.delete(
        f"/api/v1/tokens/{tok_data['id']}",
        headers={"Authorization": f"Bearer {at_bob}"},
    )
    assert bob_del.status_code == 404

    # Alice deletes token; it stops working
    alice_del = await client.delete(
        f"/api/v1/tokens/{tok_data['id']}",
        headers={"Authorization": f"Bearer {at_alice}"},
    )
    assert alice_del.status_code == 204

    after_del = await client.get(
        "/api/v1/me", headers={"Authorization": f"Bearer {raw_token}"}
    )
    assert after_del.status_code == 401
    assert after_del.json()["error"]["code"] == "unauthorized"


async def test_validation_error_never_leaks_password_and_payload_too_large(
    make_client: Callable[..., AsyncClient],
) -> None:
    async with make_client(max_request_body_bytes=256) as c:
        bad = await c.post(
            "/api/v1/auth/register",
            json={"username": "alice", "password": "pw", "device_name": "Mac"},
        )
        assert bad.status_code == 422
        body = bad.json()
        assert body["error"]["code"] == "invalid_request"
        assert "pw" not in body["error"]["message"]

        too_big = await c.post(
            "/api/v1/auth/register",
            json={
                "username": "alice",
                "password": "valid-password-123",
                "device_name": "x" * 400,
            },
            headers={"Origin": "http://localhost:3000"},
        )
        assert too_big.status_code == 413
        assert too_big.json()["error"]["code"] == "payload_too_large"
        assert too_big.headers.get("access-control-allow-origin") == "*"
