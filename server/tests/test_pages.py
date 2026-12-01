from __future__ import annotations

import uuid
from collections.abc import Callable
from datetime import datetime, timezone

from httpx import AsyncClient


def _ts(dt: datetime) -> str:
    utc = dt.astimezone(timezone.utc)
    return f"{utc:%Y-%m-%dT%H:%M:%S}.{utc.microsecond // 1000:03d}Z"


async def _register(client: AsyncClient, username: str) -> str:
    resp = await client.post(
        "/api/v1/auth/register",
        json={"username": username, "password": "password123", "device_name": "Mac"},
    )
    assert resp.status_code == 201
    return resp.json()["access_token"]


async def test_pages_rest_list_detail_trash_and_isolation(client: AsyncClient) -> None:
    tok_a = await _register(client, "alice")
    tok_b = await _register(client, "bob")
    h_a = {"Authorization": f"Bearer {tok_a}"}
    h_b = {"Authorization": f"Bearer {tok_b}"}
    dev = str(uuid.uuid4())
    now = _ts(datetime.now(timezone.utc))

    p_root1 = str(uuid.uuid4())
    p_root2 = str(uuid.uuid4())
    p_child1 = str(uuid.uuid4())
    p_trashed_root = str(uuid.uuid4())
    p_child_of_trashed = str(uuid.uuid4())

    await client.post(
        "/api/v1/sync/push",
        json={
            "device_id": dev,
            "changes": [
                {
                    "id": p_root2,
                    "base_rev": 0,
                    "parent_id": None,
                    "title": "Second",
                    "icon": None,
                    "content": "body 2",
                    "sort_order": 2048.0,
                    "is_favorite": False,
                    "created_at": now,
                    "updated_at": now,
                    "deleted_at": None,
                    "purged": False,
                },
                {
                    "id": p_root1,
                    "base_rev": 0,
                    "parent_id": None,
                    "title": "First",
                    "icon": "📄",
                    "content": "body 1",
                    "sort_order": 1024.0,
                    "is_favorite": True,
                    "created_at": now,
                    "updated_at": now,
                    "deleted_at": None,
                    "purged": False,
                },
                {
                    "id": p_child1,
                    "base_rev": 0,
                    "parent_id": p_root1,
                    "title": "Child",
                    "icon": None,
                    "content": "child body",
                    "sort_order": 1024.0,
                    "is_favorite": False,
                    "created_at": now,
                    "updated_at": now,
                    "deleted_at": None,
                    "purged": False,
                },
                {
                    "id": p_trashed_root,
                    "base_rev": 0,
                    "parent_id": None,
                    "title": "Trashed",
                    "icon": None,
                    "content": "trashed body",
                    "sort_order": 3072.0,
                    "is_favorite": False,
                    "created_at": now,
                    "updated_at": now,
                    "deleted_at": now,
                    "purged": False,
                },
                {
                    "id": p_child_of_trashed,
                    "base_rev": 0,
                    "parent_id": p_trashed_root,
                    "title": "Hidden Child",
                    "icon": None,
                    "content": "hidden",
                    "sort_order": 1024.0,
                    "is_favorite": False,
                    "created_at": now,
                    "updated_at": now,
                    "deleted_at": None,
                    "purged": False,
                },
            ],
        },
        headers=h_a,
    )

    # List root pages (default exclude trash)
    r_root = await client.get("/api/v1/pages?parent_id=root", headers=h_a)
    assert r_root.status_code == 200
    pages = r_root.json()["pages"]
    assert [p["id"] for p in pages] == [p_root1, p_root2]
    assert "content" not in pages[0]
    assert pages[0]["child_count"] == 1
    assert pages[1]["child_count"] == 0

    # Include trash shows trashed root too
    r_trash = await client.get("/api/v1/pages?include_trash=true", headers=h_a)
    assert [p["id"] for p in r_trash.json()["pages"]] == [
        p_root1,
        p_root2,
        p_trashed_root,
    ]

    # Child of trashed ancestor is hidden when include_trash=false
    r_hidden = await client.get(
        f"/api/v1/pages?parent_id={p_trashed_root}&include_trash=false",
        headers=h_a,
    )
    assert r_hidden.json()["pages"] == []

    # Detail page includes content
    r_det = await client.get(f"/api/v1/pages/{p_root1}", headers=h_a)
    assert r_det.status_code == 200
    assert r_det.json()["page"]["content"] == "body 1"

    # Bob cannot read Alice's page
    r_bob = await client.get(f"/api/v1/pages/{p_root1}", headers=h_b)
    assert r_bob.status_code == 404
    assert r_bob.json()["error"]["code"] == "not_found"


async def test_search_ai_auth_cors_and_unavailable_ollama(
    make_client: Callable[..., AsyncClient],
) -> None:
    async with make_client(ollama_url="http://127.0.0.1:59999") as c:
        tok = await _register(c, "alice")
        headers = {"Authorization": f"Bearer {tok}", "Origin": "http://localhost:3000"}
        pid = str(uuid.uuid4())

        # Unauthenticated returns 401
        unauth = await c.get("/api/v1/search?q=hello")
        assert unauth.status_code == 401

        # Create a page first so /related finds the page and fails on AI unavailability
        await c.post(
            "/api/v1/sync/push",
            json={
                "device_id": str(uuid.uuid4()),
                "changes": [
                    {
                        "id": pid,
                        "base_rev": 0,
                        "parent_id": None,
                        "title": "Hello Page",
                        "icon": None,
                        "content": "Hello world content",
                        "sort_order": 1024.0,
                        "is_favorite": False,
                        "created_at": _ts(datetime.now(timezone.utc)),
                        "updated_at": _ts(datetime.now(timezone.utc)),
                        "deleted_at": None,
                        "purged": False,
                    }
                ],
            },
            headers={"Authorization": f"Bearer {tok}"},
        )

        # Search falls back cleanly to keyword when Ollama is unreachable
        search_resp = await c.get("/api/v1/search?q=hello", headers=headers)
        assert search_resp.status_code == 200
        assert search_resp.json()["mode"] == "keyword"
        assert search_resp.headers.get("access-control-allow-origin") == "*"

        # AI status reports ready=false when Ollama is unreachable
        status_resp = await c.get("/api/v1/ai/status", headers=headers)
        assert status_resp.status_code == 200
        status_body = status_resp.json()
        assert status_body["embeddings"]["ready"] is False
        assert status_body["llm"]["ready"] is False
        assert status_resp.headers.get("access-control-allow-origin") == "*"

        # AI endpoints return 503 ai_unavailable + CORS headers when Ollama is unreachable
        for method, path, payload in (
            ("GET", f"/api/v1/pages/{pid}/related", None),
            ("POST", "/api/v1/ai/ask", {"question": "What does hello say?"}),
            ("POST", "/api/v1/ai/transform", {"action": "summarize", "text": "Hello world"}),
        ):
            resp = await c.request(method, path, json=payload, headers=headers)
            assert resp.status_code == 503
            assert resp.json()["error"]["code"] == "ai_unavailable"
            assert resp.headers.get("access-control-allow-origin") == "*"
