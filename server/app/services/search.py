from __future__ import annotations

import logging
import math
import re
import uuid
from collections.abc import Callable
from dataclasses import dataclass
from datetime import datetime
from typing import Literal

from sqlalchemy import bindparam, select, text
from sqlalchemy.dialects.postgresql import ARRAY as PG_ARRAY
from sqlalchemy.dialects.postgresql import UUID as PG_UUID
from sqlalchemy.ext.asyncio import AsyncSession

from app.errors import AppError
from app.models import Page, PageChunk
from app.schemas import SearchResponse, SearchResultOut
from app.services.chunker import build_embed_text
from app.services.ollama import (
    OllamaClient,
    OllamaDimensionMismatchError,
    OllamaUnavailableError,
)

logger = logging.getLogger("notessync.search")

RRF_K = 60
MIN_SEMANTIC_SIMILARITY = 0.25
_SNIPPET_EXCERPT_LEN = 220


@dataclass(frozen=True)
class SearchHit:
    page_id: uuid.UUID
    title: str
    icon: str | None
    heading_path: list[str]
    snippet: str
    chunk_text: str
    score: float
    chunk_id: uuid.UUID
    updated_at: datetime


_QUESTION_STOPWORDS = frozenset(
    {
        "a",
        "an",
        "and",
        "are",
        "as",
        "at",
        "be",
        "by",
        "can",
        "could",
        "did",
        "do",
        "does",
        "for",
        "from",
        "had",
        "has",
        "have",
        "how",
        "i",
        "in",
        "is",
        "it",
        "its",
        "me",
        "my",
        "of",
        "on",
        "or",
        "our",
        "should",
        "tell",
        "that",
        "the",
        "their",
        "them",
        "there",
        "these",
        "they",
        "this",
        "to",
        "was",
        "we",
        "were",
        "what",
        "when",
        "where",
        "which",
        "who",
        "why",
        "will",
        "with",
        "would",
        "you",
        "your",
    }
)


def _build_relaxed_or_query_text(query: str) -> str:
    tokens = re.findall(r"[A-Za-z0-9_]+", query)
    filtered = [t for t in tokens if t.lower() not in _QUESTION_STOPWORDS and len(t) >= 2]
    chosen = filtered or [t for t in tokens if len(t) >= 2]
    if not chosen:
        return ""
    return " OR ".join(dict.fromkeys(chosen))


def _make_excerpt(text_val: str, title: str, max_len: int = _SNIPPET_EXCERPT_LEN) -> str:
    clean = " ".join(text_val.split())
    if not clean:
        return title or "Untitled"
    if len(clean) <= max_len:
        return clean
    cut = clean[:max_len].rsplit(" ", 1)[0]
    return (cut if cut else clean[:max_len]) + "…"


def _highlight_fallback(text_val: str, query: str) -> str | None:
    words = [w for w in re.findall(r"[A-Za-z0-9]{2,}", query)]
    if not words or not text_val:
        return None
    pattern = re.compile(
        r"\b(" + "|".join(re.escape(w) for w in dict.fromkeys(words)) + r")\b",
        re.IGNORECASE,
    )
    if not pattern.search(text_val):
        return None
    excerpt = _make_excerpt(text_val, "", max_len=240)
    return pattern.sub(r"<mark>\1</mark>", excerpt)


async def get_subtree_page_ids(
    session: AsyncSession,
    *,
    user_id: uuid.UUID,
    root_page_id: uuid.UUID,
) -> list[uuid.UUID]:
    """Verify root_page_id belongs to user and return active subtree IDs."""
    root = await session.scalar(
        select(Page).where(
            Page.id == root_page_id,
            Page.user_id == user_id,
            Page.purged.is_(False),
        )
    )
    if root is None:
        raise AppError(404, "not_found", "Page not found.")

    sql = text(
        """
        WITH RECURSIVE subtree AS (
            SELECT id FROM pages
            WHERE id = :root_id
              AND user_id = :user_id
              AND purged IS FALSE
              AND deleted_at IS NULL
            UNION ALL
            SELECT p.id FROM pages p
            JOIN subtree s ON p.parent_id = s.id
            WHERE p.user_id = :user_id
              AND p.purged IS FALSE
              AND p.deleted_at IS NULL
        )
        SELECT id FROM subtree
        """
    )
    rows = (
        await session.scalars(sql, {"root_id": root_page_id, "user_id": user_id})
    ).all()
    return list(rows)


async def _keyword_search(
    session: AsyncSession,
    *,
    user_id: uuid.UUID,
    query: str,
    limit: int,
    include_trash: bool,
    allowed_page_ids: list[uuid.UUID] | None,
    dedup_by_page: bool,
    max_chunks_per_page: int | None,
    keyword_or_fallback: bool = False,
) -> list[SearchHit]:
    clean_q = query.strip()
    if not clean_q:
        return []
    if allowed_page_ids is not None and not allowed_page_ids:
        return []

    trgm_enabled = len(clean_q) >= 3
    scope_clause = "AND p.id = ANY(:allowed_ids)" if allowed_page_ids is not None else ""
    active_cte = (
        """
        active_pages AS (
            SELECT id FROM pages
            WHERE user_id = :user_id AND parent_id IS NULL AND purged IS FALSE AND deleted_at IS NULL
            UNION ALL
            SELECT p.id FROM pages p
            JOIN active_pages ap ON p.parent_id = ap.id
            WHERE p.user_id = :user_id AND p.purged IS FALSE AND p.deleted_at IS NULL
        ),
        """
        if not include_trash
        else ""
    )
    active_filter = "AND p.id IN (SELECT id FROM active_pages)" if not include_trash else ""

    trash_union = (
        f"""
        UNION ALL
        SELECT
            p.id AS page_id,
            p.title AS title,
            p.icon AS icon,
            ARRAY[]::text[] AS heading_path,
            left(p.content, 2000) AS chunk_text,
            p.id AS chunk_id,
            0 AS chunk_index,
            p.updated_at AS updated_at,
            (
                setweight(to_tsvector('simple', unaccent(p.title)), 'A')
                || setweight(to_tsvector('simple', unaccent(p.content)), 'C')
            ) AS tsv
        FROM pages p
        WHERE p.user_id = :user_id
          AND p.purged IS FALSE
          AND p.deleted_at IS NOT NULL
          AND NOT EXISTS (SELECT 1 FROM page_chunks pc WHERE pc.page_id = p.id)
          {scope_clause}
        """
        if include_trash
        else ""
    )

    sql = text(
        f"""
        WITH RECURSIVE
        {active_cte}
        q_params AS (
            SELECT
                websearch_to_tsquery('simple', unaccent(:q)) AS tsq,
                lower(unaccent(:q)) AS lq
        ),
        candidates AS (
            SELECT
                c.page_id AS page_id,
                p.title AS title,
                p.icon AS icon,
                c.heading_path AS heading_path,
                c.text AS chunk_text,
                c.id AS chunk_id,
                c.chunk_index AS chunk_index,
                p.updated_at AS updated_at,
                c.tsv AS tsv
            FROM page_chunks c
            JOIN pages p ON p.id = c.page_id
            WHERE c.user_id = :user_id
              AND p.user_id = :user_id
              AND p.purged IS FALSE
              {active_filter}
              {scope_clause}
            {trash_union}
        ),
        scored AS (
            SELECT
                cand.page_id,
                cand.title,
                cand.icon,
                cand.heading_path,
                cand.chunk_text,
                cand.chunk_id,
                cand.chunk_index,
                cand.updated_at,
                CASE
                    WHEN numnode(qp.tsq) > 0 AND cand.tsv @@ qp.tsq
                    THEN ts_rank_cd(cand.tsv, qp.tsq)
                    ELSE 0.0
                END AS ft_score,
                CASE
                    WHEN :trgm_enabled
                    THEN GREATEST(
                        similarity(lower(unaccent(cand.title)), qp.lq),
                        word_similarity(qp.lq, lower(unaccent(cand.title)))
                    )
                    ELSE 0.0
                END AS trgm_score,
                ts_headline(
                    'simple',
                    CASE WHEN cand.chunk_text <> '' THEN cand.chunk_text ELSE cand.title END,
                    qp.tsq,
                    'StartSel=<mark>, StopSel=</mark>, MaxFragments=2, MaxWords=35, MinWords=10, ShortWord=2, FragmentDelimiter= … '
                ) AS headline
            FROM candidates cand
            CROSS JOIN q_params qp
            WHERE (numnode(qp.tsq) > 0 AND cand.tsv @@ qp.tsq)
               OR (
                   :trgm_enabled AND (
                       similarity(lower(unaccent(cand.title)), qp.lq) >= 0.28
                       OR word_similarity(qp.lq, lower(unaccent(cand.title))) >= 0.48
                   )
               )
        )
        SELECT
            page_id,
            title,
            icon,
            heading_path,
            chunk_text,
            chunk_id,
            chunk_index,
            updated_at,
            (ft_score + 0.5 * CASE WHEN trgm_score >= 0.28 THEN trgm_score ELSE 0.0 END) AS score,
            headline
        FROM scored
        ORDER BY score DESC, updated_at DESC, chunk_index ASC, page_id ASC
        LIMIT :fetch_limit
        """
    )

    params: dict[str, object] = {
        "user_id": user_id,
        "q": clean_q,
        "trgm_enabled": trgm_enabled,
        "fetch_limit": max(limit * 8, 80),
    }
    if allowed_page_ids is not None:
        sql = sql.bindparams(
            bindparam("allowed_ids", type_=PG_ARRAY(PG_UUID(as_uuid=True)))
        )
        params["allowed_ids"] = allowed_page_ids

    rows = list((await session.execute(sql, params)).all())
    if not rows and keyword_or_fallback:
        or_q = _build_relaxed_or_query_text(clean_q)
        if or_q and or_q != clean_q:
            params["q"] = or_q
            rows = list((await session.execute(sql, params)).all())

    hits: list[SearchHit] = []
    per_page_count: dict[uuid.UUID, int] = {}
    seen_chunks: set[uuid.UUID] = set()
    for r in rows:
        if r.chunk_id in seen_chunks:
            continue
        cnt = per_page_count.get(r.page_id, 0)
        if dedup_by_page and cnt >= 1:
            continue
        if max_chunks_per_page is not None and cnt >= max_chunks_per_page:
            continue

        seen_chunks.add(r.chunk_id)
        per_page_count[r.page_id] = cnt + 1

        snippet = r.headline or ""
        if "<mark>" not in snippet:
            fb = _highlight_fallback(r.chunk_text, clean_q)
            if fb is not None:
                snippet = fb
            elif not snippet:
                snippet = _make_excerpt(r.chunk_text, r.title)

        hits.append(
            SearchHit(
                page_id=r.page_id,
                title=r.title,
                icon=r.icon,
                heading_path=list(r.heading_path or []),
                snippet=snippet,
                chunk_text=r.chunk_text,
                score=float(r.score),
                chunk_id=r.chunk_id,
                updated_at=r.updated_at,
            )
        )
        if len(hits) >= limit:
            break
    return hits


async def _semantic_search(
    session: AsyncSession,
    *,
    user_id: uuid.UUID,
    query_vector: list[float],
    query_text: str,
    limit: int,
    include_trash: bool,
    allowed_page_ids: list[uuid.UUID] | None,
    exclude_page_id: uuid.UUID | None,
    dedup_by_page: bool,
    max_chunks_per_page: int | None,
) -> list[SearchHit]:
    if allowed_page_ids is not None and not allowed_page_ids:
        return []

    if not session.in_transaction():
        await session.begin()
    await session.execute(text("SET LOCAL hnsw.iterative_scan = 'relaxed_order'"))

    active_cte = (
        """
        WITH RECURSIVE active_pages AS (
            SELECT id FROM pages
            WHERE user_id = :user_id AND parent_id IS NULL AND purged IS FALSE AND deleted_at IS NULL
            UNION ALL
            SELECT p.id FROM pages p
            JOIN active_pages ap ON p.parent_id = ap.id
            WHERE p.user_id = :user_id AND p.purged IS FALSE AND p.deleted_at IS NULL
        )
        """
        if not include_trash
        else ""
    )
    active_filter = "AND p.id IN (SELECT id FROM active_pages)" if not include_trash else ""
    scope_clause = "AND p.id = ANY(:allowed_ids)" if allowed_page_ids is not None else ""
    exclude_clause = "AND c.page_id <> :exclude_page_id" if exclude_page_id is not None else ""

    vec_literal = "[" + ",".join(f"{x:.8f}" for x in query_vector) + "]"
    sql = text(
        f"""
        {active_cte}
        SELECT
            c.page_id AS page_id,
            p.title AS title,
            p.icon AS icon,
            c.heading_path AS heading_path,
            c.text AS chunk_text,
            c.id AS chunk_id,
            c.chunk_index AS chunk_index,
            p.updated_at AS updated_at,
            (c.embedding <=> CAST(:q_vec AS vector)) AS distance
        FROM page_chunks c
        JOIN pages p ON p.id = c.page_id
        WHERE c.user_id = :user_id
          AND p.user_id = :user_id
          AND p.purged IS FALSE
          AND c.embedding IS NOT NULL
          {active_filter}
          {scope_clause}
          {exclude_clause}
        ORDER BY c.embedding <=> CAST(:q_vec AS vector) ASC
        LIMIT :fetch_limit
        """
    )

    params: dict[str, object] = {
        "user_id": user_id,
        "q_vec": vec_literal,
        "fetch_limit": max(limit * 10, 100),
    }
    if allowed_page_ids is not None:
        sql = sql.bindparams(
            bindparam("allowed_ids", type_=PG_ARRAY(PG_UUID(as_uuid=True)))
        )
        params["allowed_ids"] = allowed_page_ids
    if exclude_page_id is not None:
        params["exclude_page_id"] = exclude_page_id

    rows = (await session.execute(sql, params)).all()

    hits: list[SearchHit] = []
    per_page_count: dict[uuid.UUID, int] = {}
    for r in rows:
        sim = max(0.0, 1.0 - float(r.distance))
        if sim < MIN_SEMANTIC_SIMILARITY:
            continue
        cnt = per_page_count.get(r.page_id, 0)
        if dedup_by_page and cnt >= 1:
            continue
        if max_chunks_per_page is not None and cnt >= max_chunks_per_page:
            continue
        per_page_count[r.page_id] = cnt + 1

        snippet = (
            _highlight_fallback(r.chunk_text, query_text)
            if query_text
            else None
        ) or _make_excerpt(r.chunk_text, r.title)

        hits.append(
            SearchHit(
                page_id=r.page_id,
                title=r.title,
                icon=r.icon,
                heading_path=list(r.heading_path or []),
                snippet=snippet,
                chunk_text=r.chunk_text,
                score=sim,
                chunk_id=r.chunk_id,
                updated_at=r.updated_at,
            )
        )
        if len(hits) >= limit:
            break
    return hits


def _fuse_rrf(
    kw_hits: list[SearchHit],
    sem_hits: list[SearchHit],
    *,
    limit: int,
    dedup_by_page: bool,
    max_chunks_per_page: int | None,
) -> list[SearchHit]:
    kw_by_key: dict[uuid.UUID, tuple[int, SearchHit]] = {}
    sem_by_key: dict[uuid.UUID, tuple[int, SearchHit]] = {}

    for rank, h in enumerate(kw_hits, start=1):
        key = h.page_id if dedup_by_page else h.chunk_id
        kw_by_key.setdefault(key, (rank, h))
    for rank, h in enumerate(sem_hits, start=1):
        key = h.page_id if dedup_by_page else h.chunk_id
        sem_by_key.setdefault(key, (rank, h))

    all_keys = set(kw_by_key) | set(sem_by_key)
    fused: list[SearchHit] = []
    for key in all_keys:
        kw_entry = kw_by_key.get(key)
        sem_entry = sem_by_key.get(key)

        rrf_score = 0.0
        if kw_entry is not None:
            rrf_score += 1.0 / (RRF_K + kw_entry[0])
        if sem_entry is not None:
            rrf_score += 1.0 / (RRF_K + sem_entry[0])

        if kw_entry is not None and sem_entry is not None:
            r_kw, kw_h = kw_entry
            r_sem, sem_h = sem_entry
            if r_kw <= r_sem or ("<mark>" in kw_h.snippet and "<mark>" not in sem_h.snippet):
                chosen = kw_h
            else:
                chosen = sem_h
        elif kw_entry is not None:
            chosen = kw_entry[1]
        else:
            assert sem_entry is not None
            chosen = sem_entry[1]

        fused.append(
            SearchHit(
                page_id=chosen.page_id,
                title=chosen.title,
                icon=chosen.icon,
                heading_path=chosen.heading_path,
                snippet=chosen.snippet,
                chunk_text=chosen.chunk_text,
                score=rrf_score,
                chunk_id=chosen.chunk_id,
                updated_at=chosen.updated_at,
            )
        )

    fused.sort(key=lambda h: (-h.score, -h.updated_at.timestamp(), str(h.page_id)))

    if dedup_by_page or max_chunks_per_page is None:
        return fused[:limit]

    limited: list[SearchHit] = []
    per_page: dict[uuid.UUID, int] = {}
    for h in fused:
        cnt = per_page.get(h.page_id, 0)
        if cnt >= max_chunks_per_page:
            continue
        per_page[h.page_id] = cnt + 1
        limited.append(h)
        if len(limited) >= limit:
            break
    return limited


async def run_search(
    session: AsyncSession,
    *,
    user_id: uuid.UUID,
    query: str,
    mode: Literal["hybrid", "keyword", "semantic"],
    limit: int,
    include_trash: bool,
    ollama: OllamaClient,
    semantic_enabled: bool,
    disable_semantic: Callable[[], None] | None = None,
    allowed_page_ids: list[uuid.UUID] | None = None,
    dedup_by_page: bool = True,
    max_chunks_per_page: int | None = None,
    keyword_or_fallback: bool = False,
) -> tuple[list[SearchHit], Literal["hybrid", "keyword", "semantic"]]:
    clean_q = query.strip()
    if not clean_q:
        effective_mode: Literal["hybrid", "keyword", "semantic"] = (
            "keyword" if (mode != "keyword" and not semantic_enabled) else mode
        )
        return [], effective_mode

    if mode == "keyword":
        hits = await _keyword_search(
            session,
            user_id=user_id,
            query=clean_q,
            limit=limit,
            include_trash=include_trash,
            allowed_page_ids=allowed_page_ids,
            dedup_by_page=dedup_by_page,
            max_chunks_per_page=max_chunks_per_page,
            keyword_or_fallback=keyword_or_fallback,
        )
        return hits, "keyword"

    # Attempt query embedding for semantic or hybrid
    query_vec: list[float] | None = None
    if semantic_enabled:
        try:
            query_vec = await ollama.embed_query(clean_q)
        except OllamaDimensionMismatchError as exc:
            logger.error(
                "Query embedding dimension mismatch (%d != %d); disabling semantic search.",
                exc.actual_dim,
                exc.expected_dim,
            )
            if disable_semantic is not None:
                disable_semantic()
        except OllamaUnavailableError as exc:
            logger.warning("Embeddings unavailable during search; falling back to keyword: %s", exc)

    if query_vec is None:
        hits = await _keyword_search(
            session,
            user_id=user_id,
            query=clean_q,
            limit=limit,
            include_trash=include_trash,
            allowed_page_ids=allowed_page_ids,
            dedup_by_page=dedup_by_page,
            max_chunks_per_page=max_chunks_per_page,
            keyword_or_fallback=keyword_or_fallback,
        )
        return hits, "keyword"

    if mode == "semantic":
        hits = await _semantic_search(
            session,
            user_id=user_id,
            query_vector=query_vec,
            query_text=clean_q,
            limit=limit,
            include_trash=include_trash,
            allowed_page_ids=allowed_page_ids,
            exclude_page_id=None,
            dedup_by_page=dedup_by_page,
            max_chunks_per_page=max_chunks_per_page,
        )
        return hits, "semantic"

    cand_limit = max(limit * 5, 60)
    kw_hits = await _keyword_search(
        session,
        user_id=user_id,
        query=clean_q,
        limit=cand_limit,
        include_trash=include_trash,
        allowed_page_ids=allowed_page_ids,
        dedup_by_page=dedup_by_page,
        max_chunks_per_page=None,
        keyword_or_fallback=keyword_or_fallback,
    )
    sem_hits = await _semantic_search(
        session,
        user_id=user_id,
        query_vector=query_vec,
        query_text=clean_q,
        limit=cand_limit,
        include_trash=include_trash,
        allowed_page_ids=allowed_page_ids,
        exclude_page_id=None,
        dedup_by_page=dedup_by_page,
        max_chunks_per_page=None,
    )
    fused = _fuse_rrf(
        kw_hits,
        sem_hits,
        limit=limit,
        dedup_by_page=dedup_by_page,
        max_chunks_per_page=max_chunks_per_page,
    )
    return fused, "hybrid"


def hits_to_search_response(
    hits: list[SearchHit],
    mode: Literal["hybrid", "keyword", "semantic"],
) -> SearchResponse:
    return SearchResponse(
        results=[
            SearchResultOut(
                page_id=h.page_id,
                title=h.title,
                icon=h.icon,
                heading_path=h.heading_path,
                snippet=h.snippet,
                score=round(h.score, 6),
                chunk_id=h.chunk_id,
            )
            for h in hits
        ],
        mode=mode,
    )


async def find_related_pages(
    session: AsyncSession,
    *,
    user_id: uuid.UUID,
    page_id: uuid.UUID,
    limit: int,
    ollama: OllamaClient,
    semantic_enabled: bool,
    disable_semantic: Callable[[], None] | None = None,
) -> list[SearchResultOut]:
    page = await session.scalar(
        select(Page).where(
            Page.id == page_id,
            Page.user_id == user_id,
            Page.purged.is_(False),
        )
    )
    if page is None:
        raise AppError(404, "not_found", "Page not found.")

    if not semantic_enabled:
        raise AppError(
            503,
            "ai_unavailable",
            "Related pages unavailable because semantic search is disabled.",
        )

    vec_rows = (
        await session.scalars(
            select(PageChunk.embedding).where(
                PageChunk.page_id == page_id,
                PageChunk.user_id == user_id,
                PageChunk.embedding.is_not(None),
            )
        )
    ).all()

    query_vec: list[float] | None = None
    if vec_rows:
        dim = len(vec_rows[0])
        sums = [0.0] * dim
        for vec in vec_rows:
            for i, val in enumerate(vec):
                sums[i] += float(val)
        norm = math.sqrt(sum(x * x for x in sums))
        if norm > 0:
            query_vec = [x / norm for x in sums]

    if query_vec is None:
        seed_text = build_embed_text(page.title, [], page.content[:2000])
        if not seed_text.strip():
            # Still verify Ollama is reachable so down Ollama returns 503 ai_unavailable
            try:
                await ollama.list_models()
            except OllamaUnavailableError as exc:
                raise AppError(503, "ai_unavailable", str(exc)) from exc
            return []
        try:
            query_vec = await ollama.embed_query(seed_text)
        except OllamaDimensionMismatchError as exc:
            if disable_semantic is not None:
                disable_semantic()
            raise AppError(503, "ai_unavailable", str(exc)) from exc
        except OllamaUnavailableError as exc:
            raise AppError(503, "ai_unavailable", str(exc)) from exc

    hits = await _semantic_search(
        session,
        user_id=user_id,
        query_vector=query_vec,
        query_text="",
        limit=limit,
        include_trash=False,
        allowed_page_ids=None,
        exclude_page_id=page_id,
        dedup_by_page=True,
        max_chunks_per_page=1,
    )
    return [
        SearchResultOut(
            page_id=h.page_id,
            title=h.title,
            icon=h.icon,
            heading_path=h.heading_path,
            snippet=h.snippet,
            score=round(h.score, 6),
            chunk_id=h.chunk_id,
        )
        for h in hits
    ]
