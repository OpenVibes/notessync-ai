from __future__ import annotations

import json
import re
import uuid
from collections.abc import AsyncIterator, Callable
from contextlib import AbstractAsyncContextManager

from sqlalchemy import func, select
from sqlalchemy.ext.asyncio import AsyncSession

from app.config import Settings
from app.errors import AppError
from app.models import IndexQueue, Page, PageChunk
from app.schemas import (
    AiIndexStatusOut,
    AiModelStatusOut,
    AiStatusResponse,
    AskResponse,
    AskSourceOut,
    TransformAction,
    TransformResponse,
)
from app.services.ollama import OllamaClient, OllamaUnavailableError, model_in_tags
from app.services.search import SearchHit, get_subtree_page_ids, run_search

_CITATION_GROUP_RE = re.compile(r"\[(\d+(?:\s*,\s*\d+)*)\]")

_ASK_SYSTEM_PROMPT = """You are a grounded assistant for NotesSync AI. Answer the user's question using ONLY the numbered note sources provided below.

Rules:
1. Rely strictly on facts explicitly present in the provided sources. Do not invent facts or extrapolate beyond the sources.
2. Cite supporting sources inline using [1], [2], etc. matching the source numbers.
3. If the sources do not contain the answer, state plainly that the notes do not contain the answer, and do not include fabricated citations.
4. Format your answer in concise, clean Markdown."""

_TRANSFORM_SYSTEM_PROMPT = """You are an inline Markdown editor assistant for NotesSync AI.
Output ONLY the resulting Markdown text — no preamble, no explanations, no meta-commentary, and do not wrap the response in an outer ```markdown code fence.

Follow this exact Markdown subset:
- Headings: #, ##, ###
- Paragraphs and dividers (---)
- Bulleted lists (- , 2 spaces per nested level)
- Numbered lists (1. 2. ..., 3 spaces per nested level)
- To-do lists (- [ ] / - [x], 2 spaces per nested level)
- Quotes (> ) and GitHub callouts (> [!NOTE], > [!TIP], > [!IMPORTANT], > [!WARNING], > [!CAUTION])
- Fenced code blocks (```lang ... ```)
- Inline formatting: **bold**, *italic*, `code`, ~~strike~~, [text](url)
Never emit raw HTML tags."""

_ACTION_PROMPTS: dict[TransformAction, str] = {
    "summarize": "Summarize the following Markdown concisely, capturing the key points.",
    "improve": "Improve the clarity, flow, and phrasing of the following Markdown while preserving its meaning and formatting.",
    "fix_grammar": "Fix grammar, spelling, and punctuation in the following Markdown while keeping the wording, tone, and structure intact.",
    "shorter": "Make the following Markdown significantly shorter and more concise while preserving all essential points.",
    "longer": "Expand and elaborate on the following Markdown with helpful detail and clarity consistent with the original text.",
    "continue": "Continue writing naturally right after the following Markdown, matching its style, tone, and structure. Output only the continuation without repeating the input text.",
    "action_items": "Extract concrete action items from the following Markdown as a Markdown to-do checklist using `- [ ] ` items.",
    "explain": "Explain the concepts or content in the following Markdown clearly in plain Markdown.",
    "translate": "Translate the following Markdown into {target_language}, preserving Markdown structure and formatting.",
    "custom": "Follow this instruction for the Markdown below: {instruction}",
}


def _hit_to_source(hit: SearchHit) -> AskSourceOut:
    return AskSourceOut(
        page_id=hit.page_id,
        title=hit.title,
        heading_path=hit.heading_path,
        snippet=hit.snippet,
    )


def _reorder_citations(
    answer: str, retrieved: list[SearchHit]
) -> tuple[str, list[AskSourceOut]]:
    max_idx = len(retrieved)
    remap: dict[int, int] = {}
    ordered_indices: list[int] = []

    def _replace(match: re.Match[str]) -> str:
        raw_nums = [int(p.strip()) for p in match.group(1).split(",")]
        valid = [n for n in raw_nums if 1 <= n <= max_idx]
        if len(valid) != len(raw_nums):
            return match.group(0)
        parts: list[str] = []
        for n in valid:
            if n not in remap:
                ordered_indices.append(n)
                remap[n] = len(ordered_indices)
            parts.append(f"[{remap[n]}]")
        return "".join(parts)

    rewritten = _CITATION_GROUP_RE.sub(_replace, answer).strip()
    sources = [_hit_to_source(retrieved[idx - 1]) for idx in ordered_indices]
    return rewritten, sources


def _build_ask_messages(question: str, hits: list[SearchHit]) -> list[dict[str, str]]:
    source_blocks: list[str] = []
    for idx, hit in enumerate(hits, start=1):
        heading = " > ".join(hit.heading_path) if hit.heading_path else "(Top level)"
        body = hit.chunk_text.strip() or hit.snippet.strip() or "(Empty page)"
        source_blocks.append(
            f"Source [{idx}]:\nTitle: {hit.title}\nSection: {heading}\nContent:\n{body}"
        )
    user_msg = (
        "Sources:\n\n"
        + "\n\n---\n\n".join(source_blocks)
        + f"\n\nQuestion: {question}"
    )
    return [
        {"role": "system", "content": _ASK_SYSTEM_PROMPT},
        {"role": "user", "content": user_msg},
    ]


def _compute_num_ctx(messages: list[dict[str, str]], base_num_ctx: int) -> int:
    total_chars = sum(len(m["content"]) for m in messages)
    estimated_tokens = (total_chars // 2) + 2048
    return min(32768, max(base_num_ctx, estimated_tokens))


async def _ensure_llm_ready(ollama: OllamaClient, llm_model: str) -> None:
    try:
        tags = await ollama.list_models()
    except OllamaUnavailableError as exc:
        raise AppError(503, "ai_unavailable", str(exc)) from exc
    if not model_in_tags(tags, llm_model):
        raise AppError(
            503,
            "ai_unavailable",
            f"Configured LLM model '{llm_model}' is not available in Ollama.",
        )


async def _retrieve_ask_hits(
    session: AsyncSession,
    *,
    user_id: uuid.UUID,
    question: str,
    page_id: uuid.UUID | None,
    limit: int,
    ollama: OllamaClient,
    semantic_enabled: bool,
    disable_semantic: Callable[[], None] | None,
) -> list[SearchHit]:
    allowed_ids: list[uuid.UUID] | None = None
    if page_id is not None:
        allowed_ids = await get_subtree_page_ids(
            session, user_id=user_id, root_page_id=page_id
        )

    hits, _mode = await run_search(
        session,
        user_id=user_id,
        query=question,
        mode="hybrid",
        limit=limit,
        include_trash=False,
        ollama=ollama,
        semantic_enabled=semantic_enabled,
        disable_semantic=disable_semantic,
        allowed_page_ids=allowed_ids,
        dedup_by_page=False,
        max_chunks_per_page=None if page_id is not None else 2,
        keyword_or_fallback=True,
    )
    return hits


async def ask_notes(
    session: AsyncSession,
    *,
    user_id: uuid.UUID,
    question: str,
    page_id: uuid.UUID | None,
    limit: int,
    ollama: OllamaClient,
    settings: Settings,
    semantic_enabled: bool,
    disable_semantic: Callable[[], None] | None = None,
) -> AskResponse:
    hits = await _retrieve_ask_hits(
        session,
        user_id=user_id,
        question=question,
        page_id=page_id,
        limit=limit,
        ollama=ollama,
        semantic_enabled=semantic_enabled,
        disable_semantic=disable_semantic,
    )

    if not hits:
        await _ensure_llm_ready(ollama, settings.llm_model)
        return AskResponse(
            answer="Your notes do not contain any information to answer this question.",
            sources=[],
            model=settings.llm_model,
        )

    messages = _build_ask_messages(question, hits)
    num_ctx = _compute_num_ctx(messages, settings.llm_num_ctx)
    try:
        raw_answer = await ollama.chat(
            messages,
            model=settings.llm_model,
            temperature=0.1,
            num_ctx=num_ctx,
        )
    except OllamaUnavailableError as exc:
        raise AppError(503, "ai_unavailable", str(exc)) from exc

    answer, sources = _reorder_citations(raw_answer, hits)
    return AskResponse(answer=answer, sources=sources, model=settings.llm_model)


async def prepare_ask_stream(
    session: AsyncSession,
    *,
    user_id: uuid.UUID,
    question: str,
    page_id: uuid.UUID | None,
    limit: int,
    ollama: OllamaClient,
    settings: Settings,
    semantic_enabled: bool,
    disable_semantic: Callable[[], None] | None = None,
) -> AsyncIterator[str]:
    hits = await _retrieve_ask_hits(
        session,
        user_id=user_id,
        question=question,
        page_id=page_id,
        limit=limit,
        ollama=ollama,
        semantic_enabled=semantic_enabled,
        disable_semantic=disable_semantic,
    )

    if not hits:
        await _ensure_llm_ready(ollama, settings.llm_model)
        msg = "Your notes do not contain any information to answer this question."

        async def _empty_stream() -> AsyncIterator[str]:
            yield f"event: delta\ndata: {json.dumps({'text': msg})}\n\n"
            yield (
                "event: sources\ndata: "
                + json.dumps({"sources": [], "model": settings.llm_model})
                + "\n\n"
            )
            yield "event: done\ndata: {}\n\n"

        return _empty_stream()

    messages = _build_ask_messages(question, hits)
    num_ctx = _compute_num_ctx(messages, settings.llm_num_ctx)

    stream_cm: AbstractAsyncContextManager[AsyncIterator[str]] = ollama.open_chat_stream(
        messages,
        model=settings.llm_model,
        temperature=0.1,
        num_ctx=num_ctx,
    )
    try:
        chunk_iter = await stream_cm.__aenter__()
    except OllamaUnavailableError as exc:
        raise AppError(503, "ai_unavailable", str(exc)) from exc

    retrieved_sources = [_hit_to_source(h) for h in hits]

    async def _sse_stream() -> AsyncIterator[str]:
        accumulated: list[str] = []
        try:
            async for piece in chunk_iter:
                accumulated.append(piece)
                yield f"event: delta\ndata: {json.dumps({'text': piece})}\n\n"

            full_text = "".join(accumulated)
            has_valid_citation = any(
                1 <= int(n.strip()) <= len(retrieved_sources)
                for m in _CITATION_GROUP_RE.finditer(full_text)
                for n in m.group(1).split(",")
            )
            final_sources = (
                [s.model_dump(mode="json") for s in retrieved_sources]
                if has_valid_citation
                else []
            )
            yield (
                "event: sources\ndata: "
                + json.dumps({"sources": final_sources, "model": settings.llm_model})
                + "\n\n"
            )
            yield "event: done\ndata: {}\n\n"
        finally:
            await stream_cm.__aexit__(None, None, None)

    return _sse_stream()


def _strip_accidental_markdown_fence(output: str, original_input: str) -> str:
    stripped = output.strip()
    if stripped.startswith("```markdown\n") and stripped.endswith("\n```"):
        if "```markdown" not in original_input:
            return stripped[len("```markdown\n") : -len("\n```")].strip()
    if stripped.startswith("```md\n") and stripped.endswith("\n```"):
        if "```md" not in original_input:
            return stripped[len("```md\n") : -len("\n```")].strip()
    return stripped


async def transform_text(
    session: AsyncSession,
    *,
    user_id: uuid.UUID,
    action: TransformAction,
    text: str,
    instruction: str | None,
    page_id: uuid.UUID | None,
    ollama: OllamaClient,
    settings: Settings,
) -> TransformResponse:
    if action == "custom" and (not instruction or not instruction.strip()):
        raise AppError(
            422,
            "invalid_request",
            "instruction is required when action is 'custom'.",
        )

    page_context = ""
    if page_id is not None:
        page = await session.scalar(
            select(Page).where(
                Page.id == page_id,
                Page.user_id == user_id,
                Page.purged.is_(False),
            )
        )
        if page is None:
            raise AppError(404, "not_found", "Page not found.")
        page_context = f"Note title for context: {page.title or 'Untitled'}\n\n"

    template = _ACTION_PROMPTS[action]
    if action == "translate":
        target_lang = (instruction or "").strip() or "English"
        prompt_header = template.format(target_language=target_lang)
    elif action == "custom":
        prompt_header = template.format(instruction=(instruction or "").strip())
    else:
        prompt_header = template
        if instruction and instruction.strip():
            prompt_header += f"\nAdditional guidance: {instruction.strip()}"

    user_content = f"{page_context}{prompt_header}\n\n---\n{text}"
    messages = [
        {"role": "system", "content": _TRANSFORM_SYSTEM_PROMPT},
        {"role": "user", "content": user_content},
    ]
    num_ctx = _compute_num_ctx(messages, settings.llm_num_ctx)

    try:
        raw_result = await ollama.chat(
            messages,
            model=settings.llm_model,
            temperature=0.2,
            num_ctx=num_ctx,
        )
    except OllamaUnavailableError as exc:
        raise AppError(503, "ai_unavailable", str(exc)) from exc

    cleaned = _strip_accidental_markdown_fence(raw_result, text)
    return TransformResponse(result=cleaned, model=settings.llm_model)


async def get_ai_status(
    session: AsyncSession,
    *,
    user_id: uuid.UUID,
    ollama: OllamaClient,
    settings: Settings,
    semantic_enabled: bool,
) -> AiStatusResponse:
    available_models: list[str] | None = None
    try:
        available_models = await ollama.list_models()
    except OllamaUnavailableError:
        available_models = None

    embed_ready = (
        semantic_enabled
        and available_models is not None
        and model_in_tags(available_models, settings.embed_model)
    )
    llm_ready = (
        available_models is not None
        and model_in_tags(available_models, settings.llm_model)
    )

    pages_count = await session.scalar(
        select(func.count(func.distinct(PageChunk.page_id)))
        .select_from(PageChunk)
        .join(Page, Page.id == PageChunk.page_id)
        .where(
            PageChunk.user_id == user_id,
            Page.purged.is_(False),
            Page.deleted_at.is_(None),
        )
    )
    chunks_count = await session.scalar(
        select(func.count(PageChunk.id))
        .select_from(PageChunk)
        .join(Page, Page.id == PageChunk.page_id)
        .where(
            PageChunk.user_id == user_id,
            Page.purged.is_(False),
            Page.deleted_at.is_(None),
        )
    )
    pending_count = await session.scalar(
        select(func.count(IndexQueue.page_id)).where(IndexQueue.user_id == user_id)
    )

    return AiStatusResponse(
        embeddings=AiModelStatusOut(model=settings.embed_model, ready=embed_ready),
        llm=AiModelStatusOut(model=settings.llm_model, ready=llm_ready),
        index=AiIndexStatusOut(
            pages=int(pages_count or 0),
            chunks=int(chunks_count or 0),
            pending=int(pending_count or 0),
        ),
    )
