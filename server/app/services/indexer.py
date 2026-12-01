from __future__ import annotations

import asyncio
import hashlib
import logging
import time
import uuid
from collections.abc import Callable
from datetime import datetime, timedelta

from sqlalchemy import delete, func, literal_column, select, text
from sqlalchemy.ext.asyncio import AsyncEngine, AsyncSession, async_sessionmaker

from app.config import Settings
from app.models import IndexQueue, Page, PageChunk
from app.schemas import now_utc_ms
from app.services.chunker import (
    TextChunk,
    build_embed_text,
    chunk_markdown,
    compute_content_hash,
)
from app.services.ollama import (
    OllamaClient,
    OllamaDimensionMismatchError,
    OllamaUnavailableError,
)

logger = logging.getLogger("notessync.indexer")


def _page_lock_key(page_id: uuid.UUID) -> int:
    digest = hashlib.sha256(b"idx:" + page_id.bytes).digest()
    return int.from_bytes(digest[:8], "big", signed=True)


async def verify_embedding_dimension(
    ollama: OllamaClient,
    *,
    expected_dim: int,
) -> bool:
    """Verify configured embedding model matches the pgvector column dimension.

    Returns False only when the model responds with a conflicting vector length,
    logging an error so semantic search can be disabled without crashing startup.
    """
    try:
        await ollama.embed(["dimension check"], max_attempts=1)
        return True
    except OllamaDimensionMismatchError as exc:
        logger.error(
            "Embedding dimension mismatch for model '%s' (%d != %d); semantic search disabled.",
            exc.model,
            exc.actual_dim,
            exc.expected_dim,
        )
        return False
    except OllamaUnavailableError as exc:
        logger.warning(
            "Ollama unreachable or embedding model not ready during startup check: %s",
            exc,
        )
        return True


async def _has_trashed_or_missing_ancestor(
    session: AsyncSession,
    *,
    user_id: uuid.UUID,
    parent_id: uuid.UUID | None,
) -> bool:
    curr_id = parent_id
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
        if (
            row is None
            or row.user_id != user_id
            or row.purged
            or row.deleted_at is not None
        ):
            return True
        curr_id = row.parent_id
    return False


def _build_tsv_expr(title: str, heading_path: list[str], chunk_text: str):
    headings = " ".join(heading_path)
    return (
        func.setweight(
            func.to_tsvector("simple", func.unaccent(title)),
            literal_column("'A'"),
        )
        .op("||")(
            func.setweight(
                func.to_tsvector("simple", func.unaccent(headings)),
                literal_column("'B'"),
            )
        )
        .op("||")(
            func.setweight(
                func.to_tsvector("simple", func.unaccent(chunk_text)),
                literal_column("'C'"),
            )
        )
    )


class IndexWorker:
    """Background asyncio worker draining index_queue with ~2s debounce and backoff."""

    def __init__(
        self,
        *,
        engine: AsyncEngine,
        session_factory: async_sessionmaker[AsyncSession],
        ollama: OllamaClient,
        settings: Settings,
        is_semantic_enabled: Callable[[], bool],
        disable_semantic: Callable[[], None],
    ) -> None:
        self.engine = engine
        self.session_factory = session_factory
        self.ollama = ollama
        self.settings = settings
        self.is_semantic_enabled = is_semantic_enabled
        self.disable_semantic = disable_semantic
        self._stop_event = asyncio.Event()
        self._wake_event = asyncio.Event()
        # page_id -> (retry_at_monotonic, failure_count, failed_enqueued_at)
        self._backoff: dict[uuid.UUID, tuple[float, int, datetime]] = {}
        self._task: asyncio.Task[None] | None = None

    def start(self) -> asyncio.Task[None]:
        if self._task is None or self._task.done():
            self._stop_event.clear()
            self._task = asyncio.create_task(self.run(), name="notessync-index-worker")
        return self._task

    async def stop(self) -> None:
        self._stop_event.set()
        self._wake_event.set()
        if self._task is not None:
            try:
                await self._task
            except asyncio.CancelledError:
                pass
            self._task = None

    def wake(self) -> None:
        self._wake_event.set()

    def _skip_ids_in_backoff(self, now_mono: float) -> list[uuid.UUID]:
        expired: list[uuid.UUID] = []
        active: list[uuid.UUID] = []
        for pid, (retry_at, _cnt, _enq) in self._backoff.items():
            if now_mono >= retry_at:
                expired.append(pid)
            else:
                active.append(pid)
        for pid in expired:
            # Keep failure count until success clears it, just allow re-attempt now
            _, cnt, enq = self._backoff[pid]
            self._backoff[pid] = (0.0, cnt, enq)
        return active

    async def run(self) -> None:
        logger.info(
            "Background indexing worker started (debounce=%.2fs).",
            self.settings.index_debounce_seconds,
        )
        while not self._stop_event.is_set():
            try:
                processed = await self.process_once()
                if processed > 0 and not self._stop_event.is_set():
                    continue
            except asyncio.CancelledError:
                raise
            except Exception:
                logger.exception("Indexing worker cycle failed unexpectedly.")

            self._wake_event.clear()
            try:
                await asyncio.wait_for(
                    self._wake_event.wait(),
                    timeout=self.settings.index_poll_interval_seconds,
                )
            except TimeoutError:
                pass
        logger.info("Background indexing worker stopped.")

    async def process_once(self, *, batch_size: int = 10) -> int:
        """Claim and index up to batch_size debounced queue entries. Returns count handled."""
        now_utc = now_utc_ms()
        cutoff = now_utc - timedelta(seconds=self.settings.index_debounce_seconds)
        now_mono = time.monotonic()

        # Select ready candidates without holding locks across HTTP calls
        skip_ids = [
            pid
            for pid, (retry_at, _cnt, _enq) in self._backoff.items()
            if retry_at > now_mono
        ]

        async with self.session_factory() as claim_session:
            async with claim_session.begin():
                stmt = (
                    select(
                        IndexQueue.page_id,
                        IndexQueue.user_id,
                        IndexQueue.enqueued_at,
                    )
                    .where(IndexQueue.enqueued_at <= cutoff)
                    .order_by(IndexQueue.enqueued_at.asc())
                    .limit(batch_size)
                    .with_for_update(skip_locked=True)
                )
                if skip_ids:
                    stmt = stmt.where(~IndexQueue.page_id.in_(skip_ids))
                candidates = list((await claim_session.execute(stmt)).all())

        # Also check if any backed-off page was re-enqueued after its last failure
        if not candidates and skip_ids:
            async with self.session_factory() as recheck_session:
                rows = (
                    await recheck_session.execute(
                        select(
                            IndexQueue.page_id,
                            IndexQueue.user_id,
                            IndexQueue.enqueued_at,
                        ).where(
                            IndexQueue.page_id.in_(skip_ids),
                            IndexQueue.enqueued_at <= cutoff,
                        )
                    )
                ).all()
                for row in rows:
                    entry = self._backoff.get(row.page_id)
                    if entry is not None and row.enqueued_at > entry[2]:
                        candidates.append(row)

        if not candidates:
            return 0

        handled = 0
        async with self.engine.connect() as lock_conn:
            for row in candidates:
                if self._stop_event.is_set():
                    break
                page_id: uuid.UUID = row.page_id
                claimed_at: datetime = row.enqueued_at
                lock_key = _page_lock_key(page_id)

                acquired = bool(
                    (
                        await lock_conn.execute(
                            text("SELECT pg_try_advisory_lock(:k)"),
                            {"k": lock_key},
                        )
                    ).scalar()
                )
                await lock_conn.commit()
                if not acquired:
                    continue

                try:
                    await self._process_page(page_id=page_id, claimed_at=claimed_at)
                    handled += 1
                finally:
                    await lock_conn.execute(
                        text("SELECT pg_advisory_unlock(:k)"),
                        {"k": lock_key},
                    )
                    await lock_conn.commit()

        return handled

    async def _process_page(
        self,
        *,
        page_id: uuid.UUID,
        claimed_at: datetime,
    ) -> None:
        # Step 1: Read snapshot of page + existing chunks without holding locks
        async with self.session_factory() as read_session:
            page = await read_session.scalar(select(Page).where(Page.id == page_id))
            if page is None:
                is_active = False
            elif page.purged or page.deleted_at is not None:
                is_active = False
            else:
                has_trashed_anc = await _has_trashed_or_missing_ancestor(
                    read_session, user_id=page.user_id, parent_id=page.parent_id
                )
                is_active = not has_trashed_anc

            existing_embeddings: dict[str, list[float]] = {}
            if is_active:
                existing_rows = (
                    await read_session.execute(
                        select(PageChunk.content_hash, PageChunk.embedding).where(
                            PageChunk.page_id == page_id,
                            PageChunk.embedding.is_not(None),
                        )
                    )
                ).all()
                for c_hash, vec in existing_rows:
                    if vec is not None:
                        existing_embeddings[c_hash] = [float(x) for x in vec]

        if not is_active or page is None:
            async with self.session_factory() as write_session:
                async with write_session.begin():
                    await write_session.execute(
                        delete(PageChunk).where(PageChunk.page_id == page_id)
                    )
                    await write_session.execute(
                        delete(IndexQueue).where(
                            IndexQueue.page_id == page_id,
                            IndexQueue.enqueued_at == claimed_at,
                        )
                    )
            self._backoff.pop(page_id, None)
            return

        chunks = chunk_markdown(page.content, title=page.title)
        if not chunks and page.title.strip():
            embed_text = build_embed_text(page.title, [], "")
            chunks = [
                TextChunk(
                    chunk_index=0,
                    heading_path=[],
                    text="",
                    char_start=0,
                    char_end=0,
                    embed_text=embed_text,
                    content_hash=compute_content_hash(embed_text),
                )
            ]

        vectors: list[list[float] | None] = [None] * len(chunks)
        to_embed_indices: list[int] = []
        for idx, ch in enumerate(chunks):
            cached_vec = existing_embeddings.get(ch.content_hash)
            if cached_vec is not None and len(cached_vec) == self.settings.embed_dim:
                vectors[idx] = cached_vec
            else:
                to_embed_indices.append(idx)

        ollama_failed = False
        if to_embed_indices and self.is_semantic_enabled():
            texts_to_embed = [chunks[i].embed_text for i in to_embed_indices]
            try:
                embedded = await self.ollama.embed(texts_to_embed)
                for pos, vec in zip(to_embed_indices, embedded, strict=True):
                    vectors[pos] = vec
            except OllamaDimensionMismatchError as exc:
                logger.error(
                    "Embedding dimension mismatch for model '%s' (%d != %d); disabling semantic search.",
                    exc.model,
                    exc.actual_dim,
                    exc.expected_dim,
                )
                self.disable_semantic()
            except OllamaUnavailableError as exc:
                ollama_failed = True
                prev = self._backoff.get(page_id)
                failures = (prev[1] + 1) if prev is not None else 1
                delay = min(60.0, 2.0 * (2 ** (failures - 1)))
                self._backoff[page_id] = (time.monotonic() + delay, failures, claimed_at)
                logger.warning(
                    "Ollama unavailable while indexing page %s (attempt %d, retry in %.1fs): %s",
                    page_id,
                    failures,
                    delay,
                    exc,
                )

        # Step 2: Persist updated chunks and update index_queue in a quick transaction
        now = now_utc_ms()
        async with self.session_factory() as write_session:
            async with write_session.begin():
                await write_session.execute(
                    delete(PageChunk).where(PageChunk.page_id == page_id)
                )
                for idx, ch in enumerate(chunks):
                    write_session.add(
                        PageChunk(
                            id=uuid.uuid4(),
                            page_id=page.id,
                            user_id=page.user_id,
                            chunk_index=ch.chunk_index,
                            heading_path=ch.heading_path,
                            text=ch.text,
                            char_start=ch.char_start,
                            char_end=ch.char_end,
                            tsv=_build_tsv_expr(page.title, ch.heading_path, ch.text),
                            embedding=vectors[idx],
                            content_hash=ch.content_hash,
                            created_at=now,
                        )
                    )

                # Flush page_chunks (FK lock on pages) BEFORE locking index_queue
                # so lock order matches apply_change (pages -> index_queue).
                await write_session.flush()

                if not ollama_failed:
                    await write_session.execute(
                        delete(IndexQueue).where(
                            IndexQueue.page_id == page_id,
                            IndexQueue.enqueued_at == claimed_at,
                        )
                    )

        if not ollama_failed:
            self._backoff.pop(page_id, None)
