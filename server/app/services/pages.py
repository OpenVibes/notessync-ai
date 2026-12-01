from __future__ import annotations

import uuid
from datetime import datetime
from typing import Literal

from sqlalchemy import delete, func, select, text
from sqlalchemy.dialects.postgresql import insert as pg_insert
from sqlalchemy.ext.asyncio import AsyncSession

from app.errors import AppError
from app.models import IndexQueue, Page, PageChunk, PageRevision
from app.schemas import (
    PageOut,
    PageSummaryOut,
    SyncChangeIn,
    SyncChangeResultOut,
    SyncPullResponse,
    SyncPushResponse,
    normalize_utc_ms,
    now_utc_ms,
)
from app.services.merge import (
    FieldSnapshot,
    merge_scalar_fields,
    three_way_merge_content,
)

MAX_TITLE_CHARS = 500
MAX_CONTENT_BYTES = 1_048_576
MAX_ICON_CHARS = 64

PageSource = Literal["app", "mcp", "ai", "api"]


def _advisory_lock_key(user_id: uuid.UUID) -> int:
    return int.from_bytes(user_id.bytes[:8], "big", signed=True)


async def _next_seq(session: AsyncSession) -> int:
    val = await session.scalar(text("SELECT nextval('page_seq')"))
    assert val is not None
    return int(val)


async def _enqueue_index(
    session: AsyncSession,
    *,
    page_id: uuid.UUID,
    user_id: uuid.UUID,
    now: datetime,
) -> None:
    stmt = (
        pg_insert(IndexQueue)
        .values(page_id=page_id, user_id=user_id, enqueued_at=now)
        .on_conflict_do_update(
            index_elements=[IndexQueue.page_id],
            set_={"user_id": user_id, "enqueued_at": now},
        )
    )
    await session.execute(stmt)


async def _enqueue_descendants(
    session: AsyncSession,
    *,
    root_id: uuid.UUID,
    user_id: uuid.UUID,
    now: datetime,
) -> None:
    sql = text(
        """
        WITH RECURSIVE subtree AS (
            SELECT id FROM pages
            WHERE parent_id = :root_id AND user_id = :user_id AND purged IS FALSE
            UNION ALL
            SELECT p.id FROM pages p
            JOIN subtree s ON p.parent_id = s.id
            WHERE p.user_id = :user_id AND p.purged IS FALSE
        )
        INSERT INTO index_queue (page_id, user_id, enqueued_at)
        SELECT id, :user_id, :now FROM subtree
        ON CONFLICT (page_id) DO UPDATE
        SET user_id = EXCLUDED.user_id,
            enqueued_at = EXCLUDED.enqueued_at
        """
    )
    await session.execute(sql, {"root_id": root_id, "user_id": user_id, "now": now})


def _create_revision(
    session: AsyncSession,
    *,
    page: Page,
    device_id: uuid.UUID | None,
    source: PageSource,
    now: datetime,
) -> None:
    session.add(
        PageRevision(
            id=uuid.uuid4(),
            page_id=page.id,
            user_id=page.user_id,
            rev=page.rev,
            parent_id=page.parent_id,
            title=page.title,
            icon=page.icon,
            content=page.content,
            sort_order=page.sort_order,
            is_favorite=page.is_favorite,
            page_created_at=page.created_at,
            page_updated_at=page.updated_at,
            deleted_at=page.deleted_at,
            purged=page.purged,
            seq=page.seq,
            device_id=device_id,
            source=source,
            created_at=now,
        )
    )


def _opt_ts(dt: datetime | None) -> datetime | None:
    return normalize_utc_ms(dt) if dt is not None else None


def _is_identical_to_page(change: SyncChangeIn, existing: Page) -> bool:
    return (
        existing.parent_id == change.parent_id
        and existing.title == change.title
        and existing.icon == change.icon
        and existing.content == change.content
        and existing.sort_order == change.sort_order
        and existing.is_favorite == change.is_favorite
        and normalize_utc_ms(existing.created_at) == normalize_utc_ms(change.created_at)
        and normalize_utc_ms(existing.updated_at) == normalize_utc_ms(change.updated_at)
        and _opt_ts(existing.deleted_at) == _opt_ts(change.deleted_at)
        and existing.purged == change.purged
    )


async def _validate_parent_and_no_cycle(
    session: AsyncSession,
    *,
    user_id: uuid.UUID,
    page_id: uuid.UUID,
    parent_id: uuid.UUID | None,
) -> str | None:
    if parent_id is None:
        return None
    if parent_id == page_id:
        return "cycle: page cannot be its own parent"

    visited: set[uuid.UUID] = {page_id}
    curr_id: uuid.UUID | None = parent_id
    depth = 0
    while curr_id is not None:
        if curr_id in visited:
            return "cycle: parent_id creates a cycle"
        visited.add(curr_id)
        row = (
            await session.execute(
                select(Page.parent_id, Page.user_id, Page.purged).where(
                    Page.id == curr_id
                )
            )
        ).first()
        if row is None or row.user_id != user_id:
            return "not_found"
        if row.purged:
            return "purged: parent page has been permanently deleted"
        curr_id = row.parent_id
        depth += 1
        if depth > 1000:
            return "cycle: parent hierarchy exceeds maximum depth"
    return None


async def _purge_page_and_descendants(
    session: AsyncSession,
    *,
    page: Page,
    deleted_at_hint: datetime | None,
    device_id: uuid.UUID | None,
    source: PageSource,
    now: datetime,
) -> None:
    subtree_sql = text(
        """
        WITH RECURSIVE subtree AS (
            SELECT id FROM pages
            WHERE parent_id = :root_id AND user_id = :user_id AND purged IS FALSE
            UNION ALL
            SELECT p.id FROM pages p
            JOIN subtree s ON p.parent_id = s.id
            WHERE p.user_id = :user_id AND p.purged IS FALSE
        )
        SELECT id FROM subtree
        """
    )
    descendant_ids = list(
        (
            await session.scalars(
                subtree_sql, {"root_id": page.id, "user_id": page.user_id}
            )
        ).all()
    )

    # Purge root page first
    page.parent_id = None
    page.title = ""
    page.icon = None
    page.content = ""
    page.is_favorite = False
    page.deleted_at = page.deleted_at or deleted_at_hint or now
    page.updated_at = now
    page.purged = True
    page.rev += 1
    page.seq = await _next_seq(session)

    await session.flush()
    _create_revision(session, page=page, device_id=device_id, source=source, now=now)
    await session.execute(delete(PageChunk).where(PageChunk.page_id == page.id))
    await _enqueue_index(session, page_id=page.id, user_id=page.user_id, now=now)

    if descendant_ids:
        descendants = list(
            (
                await session.scalars(
                    select(Page)
                    .where(Page.id.in_(descendant_ids), Page.user_id == page.user_id)
                    .order_by(Page.id)
                    .with_for_update()
                )
            ).all()
        )
        for desc in descendants:
            if desc.purged:
                continue
            desc.parent_id = None
            desc.title = ""
            desc.icon = None
            desc.content = ""
            desc.is_favorite = False
            desc.deleted_at = desc.deleted_at or now
            desc.updated_at = now
            desc.purged = True
            desc.rev += 1
            desc.seq = await _next_seq(session)
            _create_revision(
                session, page=desc, device_id=device_id, source=source, now=now
            )
            await _enqueue_index(
                session, page_id=desc.id, user_id=desc.user_id, now=now
            )

        await session.execute(
            delete(PageChunk).where(PageChunk.page_id.in_(descendant_ids))
        )


async def _next_conflict_sort_order(
    session: AsyncSession,
    *,
    user_id: uuid.UUID,
    parent_id: uuid.UUID | None,
    original_id: uuid.UUID,
    original_sort_order: float,
) -> float:
    parent_filter = (
        Page.parent_id == parent_id if parent_id is not None else Page.parent_id.is_(None)
    )
    next_sort = await session.scalar(
        select(func.min(Page.sort_order)).where(
            Page.user_id == user_id,
            parent_filter,
            Page.id != original_id,
            Page.purged.is_(False),
            Page.sort_order > original_sort_order,
        )
    )
    if next_sort is None:
        return original_sort_order + 1024.0
    midpoint = (original_sort_order + float(next_sort)) / 2.0
    if midpoint <= original_sort_order or midpoint >= float(next_sort):
        return original_sort_order + 1.0
    return midpoint


def _build_conflict_title(primary: str, fallback: str) -> str:
    suffix = " (conflict copy)"
    base_title = primary if primary else fallback
    if not base_title:
        return "(conflict copy)"
    max_base = MAX_TITLE_CHARS - len(suffix)
    return f"{base_title[:max_base]}{suffix}"


async def _apply_change_in_tx(
    session: AsyncSession,
    *,
    user_id: uuid.UUID,
    change: SyncChangeIn,
    source: PageSource,
    device_id: uuid.UUID | None,
) -> SyncChangeResultOut:
    await session.execute(
        text("SELECT pg_advisory_xact_lock(:key)"),
        {"key": _advisory_lock_key(user_id)},
    )

    if len(change.title) > MAX_TITLE_CHARS:
        return SyncChangeResultOut(
            id=change.id,
            status="rejected",
            error=f"too_large: title exceeds {MAX_TITLE_CHARS} characters",
        )
    if len(change.content.encode("utf-8")) > MAX_CONTENT_BYTES:
        return SyncChangeResultOut(
            id=change.id,
            status="rejected",
            error="too_large: content exceeds 1 MB",
        )
    if change.icon is not None and len(change.icon) > MAX_ICON_CHARS:
        return SyncChangeResultOut(
            id=change.id,
            status="rejected",
            error=f"invalid_request: icon exceeds {MAX_ICON_CHARS} characters",
        )

    existing = await session.scalar(
        select(Page).where(Page.id == change.id).with_for_update()
    )

    # Strict user isolation: never reveal whether another user owns this UUID.
    if existing is not None and existing.user_id != user_id:
        return SyncChangeResultOut(id=change.id, status="rejected", error="not_found")

    now = now_utc_ms()

    if existing is not None and existing.purged:
        if change.purged:
            return SyncChangeResultOut(
                id=change.id,
                status="applied",
                page=PageOut.model_validate(existing),
            )
        return SyncChangeResultOut(
            id=change.id,
            status="rejected",
            error="purged: page has been permanently deleted",
        )

    # New page
    if existing is None:
        if change.base_rev != 0:
            return SyncChangeResultOut(
                id=change.id, status="rejected", error="not_found"
            )

        if not change.purged:
            parent_err = await _validate_parent_and_no_cycle(
                session,
                user_id=user_id,
                page_id=change.id,
                parent_id=change.parent_id,
            )
            if parent_err is not None:
                return SyncChangeResultOut(
                    id=change.id, status="rejected", error=parent_err
                )

        seq = await _next_seq(session)
        page = Page(
            id=change.id,
            user_id=user_id,
            parent_id=None if change.purged else change.parent_id,
            title="" if change.purged else change.title,
            icon=None if change.purged else change.icon,
            content="" if change.purged else change.content,
            sort_order=change.sort_order,
            is_favorite=False if change.purged else change.is_favorite,
            created_at=change.created_at,
            updated_at=now if change.purged else change.updated_at,
            deleted_at=(change.deleted_at or now) if change.purged else change.deleted_at,
            purged=change.purged,
            rev=1,
            seq=seq,
        )
        session.add(page)
        await session.flush()
        _create_revision(
            session, page=page, device_id=device_id, source=source, now=now
        )
        await _enqueue_index(session, page_id=page.id, user_id=user_id, now=now)
        await session.flush()
        return SyncChangeResultOut(
            id=change.id,
            status="applied",
            page=PageOut.model_validate(page),
        )

    # Existing non-purged page
    if _is_identical_to_page(change, existing):
        return SyncChangeResultOut(
            id=change.id,
            status="applied",
            page=PageOut.model_validate(existing),
        )

    # If the client's initial base_rev=0 push actually succeeded on the server
    # (response lost) and the client kept editing, treat base_rev=0 as base_rev=1.
    effective_base_rev = 1 if change.base_rev == 0 else change.base_rev

    if effective_base_rev > existing.rev:
        return SyncChangeResultOut(
            id=change.id,
            status="rejected",
            error=f"invalid_base_rev: base_rev {change.base_rev} exceeds server rev {existing.rev}",
        )

    # Fast-forward apply
    if effective_base_rev == existing.rev:
        if change.purged:
            await _purge_page_and_descendants(
                session,
                page=existing,
                deleted_at_hint=change.deleted_at,
                device_id=device_id,
                source=source,
                now=now,
            )
            await session.flush()
            return SyncChangeResultOut(
                id=change.id,
                status="applied",
                page=PageOut.model_validate(existing),
            )

        parent_err = await _validate_parent_and_no_cycle(
            session,
            user_id=user_id,
            page_id=change.id,
            parent_id=change.parent_id,
        )
        if parent_err is not None:
            return SyncChangeResultOut(
                id=change.id, status="rejected", error=parent_err
            )

        prev_trashed = existing.deleted_at is not None
        prev_parent = existing.parent_id
        existing.parent_id = change.parent_id
        existing.title = change.title
        existing.icon = change.icon
        existing.content = change.content
        existing.sort_order = change.sort_order
        existing.is_favorite = change.is_favorite
        existing.updated_at = change.updated_at
        existing.deleted_at = change.deleted_at
        existing.rev += 1
        existing.seq = await _next_seq(session)

        await session.flush()
        _create_revision(
            session, page=existing, device_id=device_id, source=source, now=now
        )
        await _enqueue_index(session, page_id=existing.id, user_id=user_id, now=now)
        if prev_trashed != (existing.deleted_at is not None) or prev_parent != existing.parent_id:
            await _enqueue_descendants(
                session, root_id=existing.id, user_id=user_id, now=now
            )
        await session.flush()
        return SyncChangeResultOut(
            id=change.id,
            status="applied",
            page=PageOut.model_validate(existing),
        )

    # Client is behind (0 < effective_base_rev < existing.rev): merge against base revision
    base_rev_row = await session.scalar(
        select(PageRevision).where(
            PageRevision.page_id == existing.id,
            PageRevision.user_id == user_id,
            PageRevision.rev == effective_base_rev,
        )
    )
    if base_rev_row is None:
        return SyncChangeResultOut(
            id=change.id,
            status="rejected",
            error=f"invalid_base_rev: revision {effective_base_rev} not found",
        )

    merged_fields = merge_scalar_fields(
        base=FieldSnapshot(
            parent_id=base_rev_row.parent_id,
            title=base_rev_row.title,
            icon=base_rev_row.icon,
            sort_order=base_rev_row.sort_order,
            is_favorite=base_rev_row.is_favorite,
            deleted_at=base_rev_row.deleted_at,
            purged=base_rev_row.purged,
        ),
        server=FieldSnapshot(
            parent_id=existing.parent_id,
            title=existing.title,
            icon=existing.icon,
            sort_order=existing.sort_order,
            is_favorite=existing.is_favorite,
            deleted_at=existing.deleted_at,
            purged=existing.purged,
        ),
        client=FieldSnapshot(
            parent_id=change.parent_id,
            title=change.title,
            icon=change.icon,
            sort_order=change.sort_order,
            is_favorite=change.is_favorite,
            deleted_at=change.deleted_at,
            purged=change.purged,
        ),
        server_updated_at=existing.updated_at,
        client_updated_at=change.updated_at,
    )

    if merged_fields.purged:
        await _purge_page_and_descendants(
            session,
            page=existing,
            deleted_at_hint=change.deleted_at,
            device_id=device_id,
            source=source,
            now=now,
        )
        await session.flush()
        return SyncChangeResultOut(
            id=change.id,
            status="merged",
            page=PageOut.model_validate(existing),
        )

    parent_err = await _validate_parent_and_no_cycle(
        session,
        user_id=user_id,
        page_id=change.id,
        parent_id=merged_fields.parent_id,
    )
    if parent_err is not None:
        return SyncChangeResultOut(
            id=change.id, status="rejected", error=parent_err
        )

    merged_content, has_conflict = three_way_merge_content(
        base_rev_row.content,
        existing.content,
        change.content,
    )

    fields_changed_on_server = (
        existing.parent_id != merged_fields.parent_id
        or existing.title != merged_fields.title
        or existing.icon != merged_fields.icon
        or existing.sort_order != merged_fields.sort_order
        or existing.is_favorite != merged_fields.is_favorite
        or _opt_ts(existing.deleted_at) != _opt_ts(merged_fields.deleted_at)
    )

    prev_trashed = existing.deleted_at is not None
    prev_parent = existing.parent_id

    if not has_conflict:
        existing.parent_id = merged_fields.parent_id
        existing.title = merged_fields.title
        existing.icon = merged_fields.icon
        existing.content = merged_content
        existing.sort_order = merged_fields.sort_order
        existing.is_favorite = merged_fields.is_favorite
        existing.deleted_at = merged_fields.deleted_at
        existing.updated_at = max(
            normalize_utc_ms(existing.updated_at),
            normalize_utc_ms(change.updated_at),
        )
        existing.rev += 1
        existing.seq = await _next_seq(session)

        await session.flush()
        _create_revision(
            session, page=existing, device_id=device_id, source=source, now=now
        )
        await _enqueue_index(session, page_id=existing.id, user_id=user_id, now=now)
        if prev_trashed != (existing.deleted_at is not None) or prev_parent != existing.parent_id:
            await _enqueue_descendants(
                session, root_id=existing.id, user_id=user_id, now=now
            )
        await session.flush()
        return SyncChangeResultOut(
            id=change.id,
            status="merged",
            page=PageOut.model_validate(existing),
        )

    # Conflict: keep server's content on original, apply non-conflicting fields if any,
    # and create a conflict copy holding the client's content.
    if fields_changed_on_server:
        existing.parent_id = merged_fields.parent_id
        existing.title = merged_fields.title
        existing.icon = merged_fields.icon
        existing.sort_order = merged_fields.sort_order
        existing.is_favorite = merged_fields.is_favorite
        existing.deleted_at = merged_fields.deleted_at
        existing.updated_at = max(
            normalize_utc_ms(existing.updated_at),
            normalize_utc_ms(change.updated_at),
        )
        existing.rev += 1
        existing.seq = await _next_seq(session)
        await session.flush()
        _create_revision(
            session, page=existing, device_id=device_id, source=source, now=now
        )
        await _enqueue_index(session, page_id=existing.id, user_id=user_id, now=now)
        if prev_trashed != (existing.deleted_at is not None) or prev_parent != existing.parent_id:
            await _enqueue_descendants(
                session, root_id=existing.id, user_id=user_id, now=now
            )

    copy_sort_order = await _next_conflict_sort_order(
        session,
        user_id=user_id,
        parent_id=existing.parent_id,
        original_id=existing.id,
        original_sort_order=existing.sort_order,
    )
    copy_seq = await _next_seq(session)
    conflict_copy = Page(
        id=uuid.uuid4(),
        user_id=user_id,
        parent_id=existing.parent_id,
        title=_build_conflict_title(change.title, existing.title),
        icon=change.icon,
        content=change.content,
        sort_order=copy_sort_order,
        is_favorite=False,
        created_at=now,
        updated_at=change.updated_at,
        deleted_at=None,
        purged=False,
        rev=1,
        seq=copy_seq,
    )
    session.add(conflict_copy)
    await session.flush()
    _create_revision(
        session, page=conflict_copy, device_id=device_id, source=source, now=now
    )
    await _enqueue_index(session, page_id=conflict_copy.id, user_id=user_id, now=now)
    await session.flush()

    return SyncChangeResultOut(
        id=change.id,
        status="conflict",
        page=PageOut.model_validate(existing),
        conflict_copy=PageOut.model_validate(conflict_copy),
    )


async def apply_change(
    session: AsyncSession,
    *,
    user_id: uuid.UUID,
    change: SyncChangeIn,
    source: PageSource = "app",
    device_id: uuid.UUID | None = None,
) -> SyncChangeResultOut:
    """Single transactional entry point for all page writes (sync push & future MCP)."""
    if session.in_transaction():
        async with session.begin_nested():
            return await _apply_change_in_tx(
                session,
                user_id=user_id,
                change=change,
                source=source,
                device_id=device_id,
            )

    async with session.begin():
        return await _apply_change_in_tx(
            session,
            user_id=user_id,
            change=change,
            source=source,
            device_id=device_id,
        )


def _topological_batch_order(changes: list[SyncChangeIn]) -> list[int]:
    """Order batch indices so parent creations run before children in the same batch.

    Preserves relative order for independent items and same-ID sequences, and falls
    back to original order if a cycle exists within the batch.
    """
    n = len(changes)
    if n <= 1:
        return list(range(n))

    first_idx_by_id: dict[uuid.UUID, int] = {}
    for idx, ch in enumerate(changes):
        first_idx_by_id.setdefault(ch.id, idx)

    deps: dict[int, set[int]] = {i: set() for i in range(n)}
    rev_deps: dict[int, list[int]] = {i: [] for i in range(n)}
    prev_same_id: dict[uuid.UUID, int] = {}

    for idx, ch in enumerate(changes):
        if ch.id in prev_same_id:
            p = prev_same_id[ch.id]
            if p not in deps[idx]:
                deps[idx].add(p)
                rev_deps[p].append(idx)
        prev_same_id[ch.id] = idx

        if ch.parent_id is not None and ch.parent_id != ch.id:
            parent_idx = first_idx_by_id.get(ch.parent_id)
            if parent_idx is not None and parent_idx != idx:
                if parent_idx not in deps[idx]:
                    deps[idx].add(parent_idx)
                    rev_deps[parent_idx].append(idx)

    import heapq

    in_degree = {i: len(deps[i]) for i in range(n)}
    heap = [i for i in range(n) if in_degree[i] == 0]
    heapq.heapify(heap)

    order: list[int] = []
    seen: set[int] = set()
    while heap:
        curr = heapq.heappop(heap)
        order.append(curr)
        seen.add(curr)
        for nxt in rev_deps[curr]:
            in_degree[nxt] -= 1
            if in_degree[nxt] == 0:
                heapq.heappush(heap, nxt)

    if len(order) < n:
        for i in range(n):
            if i not in seen:
                order.append(i)
    return order


async def push_changes(
    session: AsyncSession,
    *,
    user_id: uuid.UUID,
    device_id: uuid.UUID,
    changes: list[SyncChangeIn],
) -> SyncPushResponse:
    order = _topological_batch_order(changes)
    results_by_idx: dict[int, SyncChangeResultOut] = {}

    async with session.begin():
        for idx in order:
            results_by_idx[idx] = await apply_change(
                session,
                user_id=user_id,
                change=changes[idx],
                source="app",
                device_id=device_id,
            )

        cursor_val = await session.scalar(
            select(func.coalesce(func.max(Page.seq), 0)).where(Page.user_id == user_id)
        )

    ordered_results = [results_by_idx[i] for i in range(len(changes))]
    return SyncPushResponse(results=ordered_results, cursor=int(cursor_val or 0))


async def pull_pages(
    session: AsyncSession,
    *,
    user_id: uuid.UUID,
    since: int,
    limit: int,
) -> SyncPullResponse:
    rows = list(
        (
            await session.scalars(
                select(Page)
                .where(Page.user_id == user_id, Page.seq > since)
                .order_by(Page.seq.asc())
                .limit(limit + 1)
            )
        ).all()
    )
    has_more = len(rows) > limit
    batch = rows[:limit]
    cursor = batch[-1].seq if batch else since
    return SyncPullResponse(
        pages=[PageOut.model_validate(p) for p in batch],
        cursor=cursor,
        has_more=has_more,
    )


async def _has_trashed_or_missing_ancestor(
    session: AsyncSession,
    *,
    user_id: uuid.UUID,
    parent_id: uuid.UUID,
) -> bool:
    curr_id: uuid.UUID | None = parent_id
    visited: set[uuid.UUID] = set()
    while curr_id is not None:
        if curr_id in visited:
            return True
        visited.add(curr_id)
        row = (
            await session.execute(
                select(Page.parent_id, Page.user_id, Page.deleted_at, Page.purged).where(
                    Page.id == curr_id
                )
            )
        ).first()
        if row is None or row.user_id != user_id or row.purged or row.deleted_at is not None:
            return True
        curr_id = row.parent_id
    return False


async def list_pages(
    session: AsyncSession,
    *,
    user_id: uuid.UUID,
    parent_id: uuid.UUID | None,
    include_trash: bool,
) -> list[PageSummaryOut]:
    if parent_id is not None and not include_trash:
        if await _has_trashed_or_missing_ancestor(
            session, user_id=user_id, parent_id=parent_id
        ):
            return []

    Child = Page.__table__.alias("child_pages")
    child_count_subq = (
        select(func.count(Child.c.id))
        .where(
            Child.c.parent_id == Page.id,
            Child.c.user_id == user_id,
            Child.c.purged.is_(False),
            *(
                [Child.c.deleted_at.is_(None)]
                if not include_trash
                else []
            ),
        )
        .correlate(Page)
        .scalar_subquery()
    )

    conditions = [
        Page.user_id == user_id,
        Page.purged.is_(False),
        Page.parent_id == parent_id if parent_id is not None else Page.parent_id.is_(None),
    ]
    if not include_trash:
        conditions.append(Page.deleted_at.is_(None))

    stmt = (
        select(Page, child_count_subq.label("child_count"))
        .where(*conditions)
        .order_by(Page.sort_order.asc(), Page.created_at.asc(), Page.id.asc())
    )
    rows = (await session.execute(stmt)).all()

    return [
        PageSummaryOut(
            id=page.id,
            parent_id=page.parent_id,
            title=page.title,
            icon=page.icon,
            sort_order=page.sort_order,
            is_favorite=page.is_favorite,
            created_at=page.created_at,
            updated_at=page.updated_at,
            deleted_at=page.deleted_at,
            purged=page.purged,
            rev=page.rev,
            seq=page.seq,
            child_count=int(child_count or 0),
        )
        for page, child_count in rows
    ]


async def get_page(
    session: AsyncSession,
    *,
    user_id: uuid.UUID,
    page_id: uuid.UUID,
) -> PageOut:
    page = await session.scalar(
        select(Page).where(
            Page.id == page_id,
            Page.user_id == user_id,
            Page.purged.is_(False),
        )
    )
    if page is None:
        raise AppError(404, "not_found", "Page not found.")
    return PageOut.model_validate(page)
