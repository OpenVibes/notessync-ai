from __future__ import annotations

import uuid
from datetime import datetime, timedelta, timezone

from httpx import AsyncClient
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.models import IndexQueue, Page, PageRevision


def _ts(dt: datetime) -> str:
    utc = dt.astimezone(timezone.utc)
    return f"{utc:%Y-%m-%dT%H:%M:%S}.{utc.microsecond // 1000:03d}Z"


async def _register(client: AsyncClient, username: str) -> tuple[str, str]:
    resp = await client.post(
        "/api/v1/auth/register",
        json={"username": username, "password": "password123", "device_name": "Mac"},
    )
    assert resp.status_code == 201
    return resp.json()["access_token"], resp.json()["user"]["id"]


def _page_change(
    page_id: str,
    *,
    base_rev: int = 0,
    parent_id: str | None = None,
    title: str = "Untitled",
    icon: str | None = None,
    content: str = "",
    sort_order: float = 1024.0,
    is_favorite: bool = False,
    created_at: str | None = None,
    updated_at: str | None = None,
    deleted_at: str | None = None,
    purged: bool = False,
) -> dict:
    now = _ts(datetime.now(timezone.utc))
    return {
        "id": page_id,
        "base_rev": base_rev,
        "parent_id": parent_id,
        "title": title,
        "icon": icon,
        "content": content,
        "sort_order": sort_order,
        "is_favorite": is_favorite,
        "created_at": created_at or now,
        "updated_at": updated_at or now,
        "deleted_at": deleted_at,
        "purged": purged,
    }


async def test_apply_idempotent_repush_and_revisions(
    client: AsyncClient,
    db_session: AsyncSession,
) -> None:
    token, _ = await _register(client, "alice")
    headers = {"Authorization": f"Bearer {token}"}
    dev1 = str(uuid.uuid4())
    page_id = str(uuid.uuid4())
    t1 = _ts(datetime(2026, 12, 1, 10, 0, 0, tzinfo=timezone.utc))

    ch1 = _page_change(
        page_id,
        base_rev=0,
        title="Ideas",
        icon="💡",
        content="# Ideas\n\n- [ ] Ship v1\n",
        created_at=t1,
        updated_at=t1,
    )
    r1 = await client.post(
        "/api/v1/sync/push",
        json={"device_id": dev1, "changes": [ch1]},
        headers=headers,
    )
    assert r1.status_code == 200
    body1 = r1.json()
    assert body1["results"][0]["status"] == "applied"
    p1 = body1["results"][0]["page"]
    assert p1["rev"] == 1
    assert p1["seq"] == 1
    assert body1["cursor"] == 1

    # Idempotent retry (same payload, even with base_rev=0 as after dropped response)
    r_retry = await client.post(
        "/api/v1/sync/push",
        json={"device_id": dev1, "changes": [ch1]},
        headers=headers,
    )
    assert r_retry.status_code == 200
    assert r_retry.json()["results"][0]["status"] == "applied"
    assert r_retry.json()["results"][0]["page"]["rev"] == 1
    assert r_retry.json()["results"][0]["page"]["seq"] == 1

    # Verify revision + index_queue created
    revs = list(
        (
            await db_session.scalars(
                select(PageRevision).where(PageRevision.page_id == uuid.UUID(page_id))
            )
        ).all()
    )
    assert len(revs) == 1
    assert revs[0].source == "app"
    assert str(revs[0].device_id) == dev1

    queued = await db_session.scalar(
        select(IndexQueue).where(IndexQueue.page_id == uuid.UUID(page_id))
    )
    assert queued is not None


async def test_merged_scalar_fields_and_content(client: AsyncClient) -> None:
    token, _ = await _register(client, "alice")
    headers = {"Authorization": f"Bearer {token}"}
    dev_a = str(uuid.uuid4())
    dev_b = str(uuid.uuid4())
    page_id = str(uuid.uuid4())

    t1 = datetime(2026, 12, 1, 10, 0, 0, tzinfo=timezone.utc)
    t2 = t1 + timedelta(minutes=5)
    t3 = t1 + timedelta(minutes=10)
    t0_older = t1 + timedelta(minutes=2)

    base_content = "Line 1\nLine 2\nLine 3\nLine 4\nLine 5\n"
    await client.post(
        "/api/v1/sync/push",
        json={
            "device_id": dev_a,
            "changes": [
                _page_change(
                    page_id,
                    base_rev=0,
                    title="Original",
                    icon="📝",
                    content=base_content,
                    is_favorite=False,
                    created_at=_ts(t1),
                    updated_at=_ts(t1),
                )
            ],
        },
        headers=headers,
    )

    # Device A updates title and line 1 at t2
    await client.post(
        "/api/v1/sync/push",
        json={
            "device_id": dev_a,
            "changes": [
                _page_change(
                    page_id,
                    base_rev=1,
                    title="Server Title",
                    icon="📝",
                    content="Line 1 edited by A\nLine 2\nLine 3\nLine 4\nLine 5\n",
                    is_favorite=False,
                    created_at=_ts(t1),
                    updated_at=_ts(t2),
                )
            ],
        },
        headers=headers,
    )

    # Device B (offline at base_rev=1) sets is_favorite=True, changes title with OLDER t0_older (server wins title),
    # and edits line 5 (non-overlapping content -> clean merge)
    r_merge = await client.post(
        "/api/v1/sync/push",
        json={
            "device_id": dev_b,
            "changes": [
                _page_change(
                    page_id,
                    base_rev=1,
                    title="Older Client Title",
                    icon="📝",
                    content="Line 1\nLine 2\nLine 3\nLine 4\nLine 5 edited by B\n",
                    is_favorite=True,
                    created_at=_ts(t1),
                    updated_at=_ts(t0_older),
                )
            ],
        },
        headers=headers,
    )
    assert r_merge.status_code == 200
    res = r_merge.json()["results"][0]
    assert res["status"] == "merged"
    assert res["conflict_copy"] is None
    merged_page = res["page"]
    assert merged_page["rev"] == 3
    assert merged_page["title"] == "Server Title"  # server t2 > client t0_older
    assert merged_page["is_favorite"] is True  # client changed, server didn't
    assert (
        merged_page["content"]
        == "Line 1 edited by A\nLine 2\nLine 3\nLine 4\nLine 5 edited by B\n"
    )

    # Now Device A at base_rev=1 (also behind!) sets icon with LATER t3 -> client wins
    r_merge2 = await client.post(
        "/api/v1/sync/push",
        json={
            "device_id": dev_a,
            "changes": [
                _page_change(
                    page_id,
                    base_rev=1,
                    title="Newer Client Title",
                    icon="🚀",
                    content=base_content,
                    is_favorite=False,
                    created_at=_ts(t1),
                    updated_at=_ts(t3),
                )
            ],
        },
        headers=headers,
    )
    assert r_merge2.status_code == 200
    res2 = r_merge2.json()["results"][0]
    assert res2["status"] == "merged"
    assert res2["page"]["title"] == "Newer Client Title"
    assert res2["page"]["icon"] == "🚀"
    # Content stayed merged because Device A didn't change content relative to base_rev=1
    assert (
        res2["page"]["content"]
        == "Line 1 edited by A\nLine 2\nLine 3\nLine 4\nLine 5 edited by B\n"
    )


async def test_conflict_creates_conflict_copy_with_sort_order(
    client: AsyncClient,
) -> None:
    token, _ = await _register(client, "alice")
    headers = {"Authorization": f"Bearer {token}"}
    dev_a = str(uuid.uuid4())
    dev_b = str(uuid.uuid4())
    page_id = str(uuid.uuid4())
    sibling_id = str(uuid.uuid4())

    t1 = datetime(2026, 12, 1, 10, 0, 0, tzinfo=timezone.utc)
    t2 = t1 + timedelta(minutes=5)
    t3 = t1 + timedelta(minutes=10)

    await client.post(
        "/api/v1/sync/push",
        json={
            "device_id": dev_a,
            "changes": [
                _page_change(
                    page_id,
                    base_rev=0,
                    title="Spec",
                    content="Alpha\nBeta\n",
                    sort_order=1000.0,
                    created_at=_ts(t1),
                    updated_at=_ts(t1),
                ),
                _page_change(
                    sibling_id,
                    base_rev=0,
                    title="Next Page",
                    content="",
                    sort_order=2000.0,
                    created_at=_ts(t1),
                    updated_at=_ts(t1),
                ),
            ],
        },
        headers=headers,
    )

    # Device A modifies line 1
    await client.post(
        "/api/v1/sync/push",
        json={
            "device_id": dev_a,
            "changes": [
                _page_change(
                    page_id,
                    base_rev=1,
                    title="Spec",
                    content="Alpha from A\nBeta\n",
                    sort_order=1000.0,
                    created_at=_ts(t1),
                    updated_at=_ts(t2),
                )
            ],
        },
        headers=headers,
    )

    # Device B (base_rev=1) modifies same line AND sets is_favorite=True
    r_conf = await client.post(
        "/api/v1/sync/push",
        json={
            "device_id": dev_b,
            "changes": [
                _page_change(
                    page_id,
                    base_rev=1,
                    title="Spec",
                    content="Alpha from B\nBeta\n",
                    sort_order=1000.0,
                    is_favorite=True,
                    created_at=_ts(t1),
                    updated_at=_ts(t3),
                )
            ],
        },
        headers=headers,
    )
    assert r_conf.status_code == 200
    res = r_conf.json()["results"][0]
    assert res["status"] == "conflict"
    assert res["page"]["content"] == "Alpha from A\nBeta\n"
    assert res["page"]["is_favorite"] is True  # non-conflicting field applied

    cc = res["conflict_copy"]
    assert cc is not None
    assert cc["id"] != page_id
    assert cc["title"] == "Spec (conflict copy)"
    assert cc["content"] == "Alpha from B\nBeta\n"
    assert 1000.0 < cc["sort_order"] < 2000.0
    assert cc["rev"] == 1


async def test_rejected_cycle_oversized_and_purged(client: AsyncClient) -> None:
    token, _ = await _register(client, "alice")
    headers = {"Authorization": f"Bearer {token}"}
    dev = str(uuid.uuid4())

    p1, p2, p3 = str(uuid.uuid4()), str(uuid.uuid4()), str(uuid.uuid4())
    await client.post(
        "/api/v1/sync/push",
        json={
            "device_id": dev,
            "changes": [
                _page_change(p1, base_rev=0, title="P1"),
                _page_change(p2, base_rev=0, parent_id=p1, title="P2"),
                _page_change(p3, base_rev=0, parent_id=p2, title="P3"),
            ],
        },
        headers=headers,
    )

    # Self-cycle, multi-hop cycle, oversized title/content in one batch alongside valid page
    p4 = str(uuid.uuid4())
    r = await client.post(
        "/api/v1/sync/push",
        json={
            "device_id": dev,
            "changes": [
                _page_change(p1, base_rev=1, parent_id=p1, title="Self cycle"),
                _page_change(p1, base_rev=1, parent_id=p3, title="3-hop cycle"),
                _page_change(p4, base_rev=0, title="x" * 501),
                _page_change(p4, base_rev=0, title="Too big", content="a" * 1_048_577),
                _page_change(p4, base_rev=0, title="Valid P4"),
            ],
        },
        headers=headers,
    )
    assert r.status_code == 200
    results = r.json()["results"]
    assert results[0]["status"] == "rejected"
    assert "cycle" in results[0]["error"]
    assert results[1]["status"] == "rejected"
    assert "cycle" in results[1]["error"]
    assert results[2]["status"] == "rejected"
    assert results[3]["status"] == "rejected"
    assert results[4]["status"] == "applied"

    # Batch > 100 changes -> 422 invalid_request
    over_batch = await client.post(
        "/api/v1/sync/push",
        json={
            "device_id": dev,
            "changes": [_page_change(str(uuid.uuid4()), title=f"N{i}") for i in range(101)],
        },
        headers=headers,
    )
    assert over_batch.status_code == 422
    assert over_batch.json()["error"]["code"] == "invalid_request"


async def test_purge_cascade_and_pull_paging(client: AsyncClient) -> None:
    token, _ = await _register(client, "alice")
    headers = {"Authorization": f"Bearer {token}"}
    dev = str(uuid.uuid4())

    root_id, child_id, grand_id = str(uuid.uuid4()), str(uuid.uuid4()), str(uuid.uuid4())
    other1, other2 = str(uuid.uuid4()), str(uuid.uuid4())

    # Push child before root in same batch to verify topological ordering
    r_create = await client.post(
        "/api/v1/sync/push",
        json={
            "device_id": dev,
            "changes": [
                _page_change(grand_id, base_rev=0, parent_id=child_id, title="Grand"),
                _page_change(child_id, base_rev=0, parent_id=root_id, title="Child"),
                _page_change(root_id, base_rev=0, title="Root", content="secret"),
                _page_change(other1, base_rev=0, title="Other 1"),
                _page_change(other2, base_rev=0, title="Other 2"),
            ],
        },
        headers=headers,
    )
    assert all(res["status"] == "applied" for res in r_create.json()["results"])

    # Pull paging with limit=2 across 5 pages
    p1 = await client.get("/api/v1/sync/pull?since=0&limit=2", headers=headers)
    assert p1.status_code == 200
    b1 = p1.json()
    assert len(b1["pages"]) == 2
    assert b1["has_more"] is True
    assert b1["cursor"] == b1["pages"][-1]["seq"]

    p2 = await client.get(
        f"/api/v1/sync/pull?since={b1['cursor']}&limit=2", headers=headers
    )
    b2 = p2.json()
    assert len(b2["pages"]) == 2
    assert b2["has_more"] is True

    p3 = await client.get(
        f"/api/v1/sync/pull?since={b2['cursor']}&limit=2", headers=headers
    )
    b3 = p3.json()
    assert len(b3["pages"]) == 1
    assert b3["has_more"] is False
    cursor_before_purge = b3["cursor"]

    # Purge root -> cascades to child & grandchild as emptied tombstones
    r_purge = await client.post(
        "/api/v1/sync/push",
        json={
            "device_id": dev,
            "changes": [
                _page_change(root_id, base_rev=1, title="Root", purged=True),
            ],
        },
        headers=headers,
    )
    assert r_purge.status_code == 200
    assert r_purge.json()["results"][0]["status"] == "applied"
    assert r_purge.json()["results"][0]["page"]["purged"] is True
    assert r_purge.json()["results"][0]["page"]["content"] == ""

    # Pull since before purge returns all 3 tombstones
    pulled_tombstones = await client.get(
        f"/api/v1/sync/pull?since={cursor_before_purge}&limit=500",
        headers=headers,
    )
    tombstones = pulled_tombstones.json()["pages"]
    assert {t["id"] for t in tombstones} == {root_id, child_id, grand_id}
    assert all(t["purged"] is True and t["title"] == "" and t["content"] == "" for t in tombstones)

    # Attempting to un-purge / edit a purged child is rejected
    r_edit_purged = await client.post(
        "/api/v1/sync/push",
        json={
            "device_id": dev,
            "changes": [
                _page_change(child_id, base_rev=2, title="Revived", purged=False),
            ],
        },
        headers=headers,
    )
    assert r_edit_purged.json()["results"][0]["status"] == "rejected"
    assert "purged" in r_edit_purged.json()["results"][0]["error"]


async def test_user_isolation(client: AsyncClient) -> None:
    tok_a, _ = await _register(client, "alice")
    tok_b, _ = await _register(client, "bob")
    dev = str(uuid.uuid4())
    alice_page = str(uuid.uuid4())

    await client.post(
        "/api/v1/sync/push",
        json={
            "device_id": dev,
            "changes": [_page_change(alice_page, base_rev=0, title="Alice Secret")],
        },
        headers={"Authorization": f"Bearer {tok_a}"},
    )

    # Bob cannot pull Alice's pages
    bob_pull = await client.get(
        "/api/v1/sync/pull?since=0", headers={"Authorization": f"Bearer {tok_b}"}
    )
    assert bob_pull.json()["pages"] == []

    # Bob pushing Alice's page id or using Alice's page as parent_id -> rejected with not_found
    bob_child = str(uuid.uuid4())
    bob_push = await client.post(
        "/api/v1/sync/push",
        json={
            "device_id": dev,
            "changes": [
                _page_change(alice_page, base_rev=0, title="Hijack"),
                _page_change(bob_child, base_rev=0, parent_id=alice_page, title="Probe"),
            ],
        },
        headers={"Authorization": f"Bearer {tok_b}"},
    )
    res = bob_push.json()["results"]
    assert res[0]["status"] == "rejected"
    assert res[0]["error"] == "not_found"
    assert res[1]["status"] == "rejected"
    assert res[1]["error"] == "not_found"


async def test_timestamps_without_ms_soft_delete_restore_and_mcp_apply_change(
    client: AsyncClient,
    db_session: AsyncSession,
) -> None:
    from app.schemas import SyncChangeIn
    from app.services.pages import apply_change

    token, user_id_str = await _register(client, "alice")
    user_id = uuid.UUID(user_id_str)
    headers = {"Authorization": f"Bearer {token}"}
    dev = str(uuid.uuid4())
    page_id = str(uuid.uuid4())

    # Timestamp without milliseconds and non-UTC offset
    r1 = await client.post(
        "/api/v1/sync/push",
        json={
            "device_id": dev,
            "changes": [
                _page_change(
                    page_id,
                    base_rev=0,
                    title="Notes",
                    content="Initial\n",
                    created_at="2026-12-01T16:20:00Z",
                    updated_at="2026-12-01T21:50:00+05:30",
                    deleted_at="2026-12-01T16:21:00Z",
                )
            ],
        },
        headers=headers,
    )
    assert r1.status_code == 200
    p1 = r1.json()["results"][0]["page"]
    assert p1["created_at"] == "2026-12-01T16:20:00.000Z"
    assert p1["updated_at"] == "2026-12-01T16:20:00.000Z"
    assert p1["deleted_at"] == "2026-12-01T16:21:00.000Z"

    # Restore page (clear deleted_at)
    r2 = await client.post(
        "/api/v1/sync/push",
        json={
            "device_id": dev,
            "changes": [
                _page_change(
                    page_id,
                    base_rev=1,
                    title="Notes",
                    content="Initial\n",
                    created_at="2026-12-01T16:20:00Z",
                    updated_at="2026-12-01T16:25:00Z",
                    deleted_at=None,
                )
            ],
        },
        headers=headers,
    )
    assert r2.status_code == 200
    assert r2.json()["results"][0]["page"]["deleted_at"] is None
    assert r2.json()["results"][0]["page"]["rev"] == 2

    # Direct service call with source="mcp" (reused by Part 2)
    mcp_res = await apply_change(
        db_session,
        user_id=user_id,
        change=SyncChangeIn(
            id=uuid.UUID(page_id),
            base_rev=2,
            parent_id=None,
            title="Notes by MCP",
            icon=None,
            content="Updated by MCP\n",
            sort_order=1024.0,
            is_favorite=False,
            created_at="2026-12-01T16:20:00Z",
            updated_at="2026-12-01T16:30:00Z",
            deleted_at=None,
            purged=False,
        ),
        source="mcp",
        device_id=None,
    )
    assert mcp_res.status == "applied"
    assert mcp_res.page is not None
    assert mcp_res.page.rev == 3
    assert mcp_res.page.seq > p1["seq"]

    revs = list(
        (
            await db_session.scalars(
                select(PageRevision)
                .where(PageRevision.page_id == uuid.UUID(page_id))
                .order_by(PageRevision.rev.asc())
            )
        ).all()
    )
    assert [r.source for r in revs] == ["app", "app", "mcp"]
    assert revs[-1].device_id is None


async def test_lost_initial_push_base_rev_zero_treated_as_rev_1(
    client: AsyncClient,
) -> None:
    token, _ = await _register(client, "alice")
    headers = {"Authorization": f"Bearer {token}"}
    dev_a = str(uuid.uuid4())
    dev_b = str(uuid.uuid4())

    t1 = datetime(2026, 12, 1, 10, 0, 0, tzinfo=timezone.utc)
    t2 = t1 + timedelta(minutes=2)
    t3 = t1 + timedelta(minutes=5)

    # Case 1: Initial push created rev 1, client didn't get response, kept editing with base_rev=0
    p_ff = str(uuid.uuid4())
    r1 = await client.post(
        "/api/v1/sync/push",
        json={
            "device_id": dev_a,
            "changes": [
                _page_change(
                    p_ff,
                    base_rev=0,
                    title="Draft",
                    content="Line 1\n",
                    created_at=_ts(t1),
                    updated_at=_ts(t1),
                )
            ],
        },
        headers=headers,
    )
    assert r1.json()["results"][0]["page"]["rev"] == 1

    r_retry_edited = await client.post(
        "/api/v1/sync/push",
        json={
            "device_id": dev_a,
            "changes": [
                _page_change(
                    p_ff,
                    base_rev=0,
                    title="Draft v2",
                    content="Line 1\nLine 2\n",
                    created_at=_ts(t1),
                    updated_at=_ts(t2),
                )
            ],
        },
        headers=headers,
    )
    assert r_retry_edited.status_code == 200
    res_ff = r_retry_edited.json()["results"][0]
    assert res_ff["status"] == "applied"
    assert res_ff["page"]["rev"] == 2
    assert res_ff["page"]["title"] == "Draft v2"

    # Case 2: Initial push created rev 1 (response lost), another device updated server to rev 2,
    # then original client edits another line offline and pushes with base_rev=0 -> merged against rev 1
    p_merge = str(uuid.uuid4())
    await client.post(
        "/api/v1/sync/push",
        json={
            "device_id": dev_a,
            "changes": [
                _page_change(
                    p_merge,
                    base_rev=0,
                    title="Shared Note",
                    content="Top\nMid1\nMid2\nMid3\nBottom\n",
                    created_at=_ts(t1),
                    updated_at=_ts(t1),
                )
            ],
        },
        headers=headers,
    )
    await client.post(
        "/api/v1/sync/push",
        json={
            "device_id": dev_b,
            "changes": [
                _page_change(
                    p_merge,
                    base_rev=1,
                    title="Shared Note",
                    content="Top edited by B\nMid1\nMid2\nMid3\nBottom\n",
                    created_at=_ts(t1),
                    updated_at=_ts(t2),
                )
            ],
        },
        headers=headers,
    )

    r_base0_merge = await client.post(
        "/api/v1/sync/push",
        json={
            "device_id": dev_a,
            "changes": [
                _page_change(
                    p_merge,
                    base_rev=0,
                    title="Shared Note",
                    content="Top\nMid1\nMid2\nMid3\nBottom edited by A\n",
                    is_favorite=True,
                    created_at=_ts(t1),
                    updated_at=_ts(t3),
                )
            ],
        },
        headers=headers,
    )
    assert r_base0_merge.status_code == 200
    res_m = r_base0_merge.json()["results"][0]
    assert res_m["status"] == "merged"
    assert res_m["page"]["rev"] == 3
    assert res_m["page"]["is_favorite"] is True
    assert (
        res_m["page"]["content"]
        == "Top edited by B\nMid1\nMid2\nMid3\nBottom edited by A\n"
    )

