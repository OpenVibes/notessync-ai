from __future__ import annotations

import contextvars
import re
import uuid
from datetime import datetime, timezone
from typing import Annotated, Literal

from fastapi import FastAPI
from mcp.server.fastmcp import FastMCP
from mcp.server.fastmcp.exceptions import ToolError
from mcp.server.transport_security import TransportSecuritySettings
from pydantic import BaseModel, Field
from sqlalchemy import func, select, text
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker
from starlette.types import ASGIApp, Receive, Scope, Send

from app.deps import authenticate_bearer_header
from app.errors import AppError, error_response
from app.models import Page, User
from app.schemas import SyncChangeIn, now_utc_ms
from app.services import ai as ai_service
from app.services.merge import canonical_content
from app.services import pages as pages_service
from app.services import search as search_service
from app.services.ollama import OllamaClient

MCP_INSTRUCTIONS = """NotesSync AI MCP Server

Use these tools to read, search, organize, and edit the user's nested Markdown notes.

Workflow:
- Use `search_notes` followed by `read_page` to find and inspect relevant notes before editing.
- Use `list_pages` or `get_page_tree` to browse the page hierarchy.
- Prefer `edit_page` for targeted changes (each `old_text` must match uniquely; pass `expected_rev` to prevent overwriting concurrent edits), `append_to_page` to add content to the end of a page or section, and `update_page` when replacing an entire title or body.
- All page IDs are UUID v4 strings. Always preserve IDs when referencing pages.

Markdown subset (all content uses canonical Markdown):
- Headings: `# `, `## `, `### `
- Paragraphs (consecutive non-blank lines) and dividers (`---`)
- Lists: `- ` (2-space nesting), `1. ` (3-space nesting), `- [ ] ` / `- [x] ` (2-space nesting)
- Quotes (`> `) and GitHub callouts (`> [!NOTE]`, `> [!TIP]`, `> [!IMPORTANT]`, `> [!WARNING]`, `> [!CAUTION]`)
- Fenced code blocks (```` ```lang ... ``` ````), images (`![alt](url)`), GFM pipe tables
- Inline: `**bold**`, `*italic*`, `` `code` ``, `~~strike~~`, `[text](https://...)`, and page links `[Title](page://<page-id>)`
"""

_current_mcp_user: contextvars.ContextVar[User | None] = contextvars.ContextVar(
    "notessync_mcp_user", default=None
)

_HEADING_LINE_RE = re.compile(r"^(#{1,3}) (.*)$")
_FENCE_LINE_RE = re.compile(r"^(```+|~~~+)(.*)$")
_LIST_LINE_RE = re.compile(r"^ *(?:- \[[ xX]\](?: |$)|- |\d+\. )")


class EditOperation(BaseModel):
    old_text: str = Field(..., description="Exact existing substring to replace (must appear once).")
    new_text: str = Field(..., description="Replacement text.")


def _parse_uuid(raw: str, field_name: str) -> uuid.UUID:
    try:
        return uuid.UUID(raw.strip())
    except (ValueError, AttributeError) as exc:
        raise ToolError(f"Invalid {field_name}: '{raw}' is not a valid UUID.") from exc


def _parse_optional_parent_id(raw: str | None, field_name: str = "parent_id") -> uuid.UUID | None:
    if raw is None:
        return None
    cleaned = raw.strip()
    if cleaned == "" or cleaned.lower() == "root":
        return None
    return _parse_uuid(cleaned, field_name)


def _fmt_ts(dt: datetime | None) -> str:
    if dt is None:
        return "null"
    utc = dt.astimezone(timezone.utc)
    return f"{utc:%Y-%m-%dT%H:%M:%S}.{utc.microsecond // 1000:03d}Z"


def _strip_heading_hashes(raw: str) -> str:
    return re.sub(r"^#{1,6}\s+", "", raw.strip()).strip()


def _append_content_text(
    existing_content: str,
    new_content: str,
    under_heading: str | None,
) -> str:
    addition = new_content.strip("\n")
    if not addition.strip():
        raise ToolError("content must not be empty.")

    if under_heading is None or not under_heading.strip():
        if not existing_content.strip():
            return addition + "\n"
        existing_trimmed = existing_content.rstrip("\n")
        last_line = existing_trimmed.rsplit("\n", 1)[-1]
        first_new_line = addition.split("\n", 1)[0]
        sep = (
            "\n"
            if (_LIST_LINE_RE.match(last_line) and _LIST_LINE_RE.match(first_new_line))
            else "\n\n"
        )
        return f"{existing_trimmed}{sep}{addition}\n"

    target_heading = _strip_heading_hashes(under_heading)
    lines = existing_content.splitlines()

    # Scan headings outside code fences
    headings: list[tuple[int, int, str]] = []
    in_fence_char: str | None = None
    in_fence_len = 0
    for idx, ln in enumerate(lines):
        if in_fence_char is not None:
            stripped = ln.strip()
            if len(stripped) >= in_fence_len and set(stripped) == {in_fence_char}:
                in_fence_char = None
            continue
        fence_m = _FENCE_LINE_RE.match(ln)
        if fence_m:
            in_fence_char = fence_m.group(1)[0]
            in_fence_len = len(fence_m.group(1))
            continue
        h_m = _HEADING_LINE_RE.match(ln)
        if h_m:
            headings.append((idx, len(h_m.group(1)), h_m.group(2).strip()))

    matched: tuple[int, int, str] | None = None
    for h in headings:
        if h[2] == target_heading:
            matched = h
            break
    if matched is None:
        target_lower = target_heading.lower()
        for h in headings:
            if h[2].lower() == target_lower:
                matched = h
                break

    if matched is None:
        raise ToolError(f"Heading '{under_heading}' not found in page.")

    match_line_idx, match_level, _ = matched
    section_end_idx = len(lines)
    for idx, lvl, _ in headings:
        if idx > match_line_idx and lvl <= match_level:
            section_end_idx = idx
            break

    before = lines[:section_end_idx]
    after = lines[section_end_idx:]

    while before and before[-1].strip() == "":
        before.pop()
    while after and after[0].strip() == "":
        after.pop(0)

    add_lines = addition.splitlines()
    last_before = before[-1] if before else ""
    first_add = add_lines[0] if add_lines else ""
    is_list_join = bool(
        before
        and len(before) - 1 > match_line_idx
        and _LIST_LINE_RE.match(last_before)
        and _LIST_LINE_RE.match(first_add)
    )

    new_lines: list[str] = list(before)
    if not is_list_join:
        new_lines.append("")
    new_lines.extend(add_lines)
    if after:
        new_lines.append("")
        new_lines.extend(after)

    return "\n".join(new_lines) + "\n"


async def _next_append_sort_order(
    session: AsyncSession,
    *,
    user_id: uuid.UUID,
    parent_id: uuid.UUID | None,
) -> float:
    parent_filter = (
        Page.parent_id == parent_id if parent_id is not None else Page.parent_id.is_(None)
    )
    max_sort = await session.scalar(
        select(func.max(Page.sort_order)).where(
            Page.user_id == user_id,
            parent_filter,
            Page.purged.is_(False),
        )
    )
    if max_sort is None:
        return 1024.0
    return float(max_sort) + 1024.0


class McpAuthASGIApp:
    """ASGI wrapper authenticating Bearer tokens before requests enter FastMCP."""

    def __init__(self, *, fastapi_app: FastAPI, mcp_app: ASGIApp) -> None:
        self.fastapi_app = fastapi_app
        self.mcp_app = mcp_app

    async def __call__(self, scope: Scope, receive: Receive, send: Send) -> None:
        if scope["type"] != "http":
            await self.mcp_app(scope, receive, send)
            return

        headers = dict(scope.get("headers") or [])
        auth_raw = headers.get(b"authorization")
        auth_header = auth_raw.decode("latin1") if auth_raw is not None else None

        session_factory: async_sessionmaker[AsyncSession] = (
            self.fastapi_app.state.session_factory
        )
        settings = self.fastapi_app.state.settings

        try:
            user = await authenticate_bearer_header(
                auth_header,
                session_factory=session_factory,
                settings=settings,
            )
        except AppError as exc:
            resp = error_response(exc.status_code, exc.code, exc.message, exc.headers)
            await resp(scope, receive, send)
            return

        state = scope.setdefault("state", {})
        if isinstance(state, dict):
            state["user_id"] = str(user.id)

        child_scope = dict(scope)
        child_scope["path"] = "/"
        child_scope["raw_path"] = b"/"
        child_scope["root_path"] = ""

        token = _current_mcp_user.set(user)
        try:
            await self.mcp_app(child_scope, receive, send)
        finally:
            _current_mcp_user.reset(token)


def create_mcp_bundle(fastapi_app: FastAPI) -> tuple[FastMCP, ASGIApp]:
    """Create the FastMCP server with all §7 tools and its auth-wrapped ASGI app."""
    mcp = FastMCP(
        name="NotesSync AI",
        instructions=MCP_INSTRUCTIONS,
        stateless_http=True,
        streamable_http_path="/",
        transport_security=TransportSecuritySettings(
            enable_dns_rebinding_protection=False,
        ),
    )

    def _require_user() -> User:
        user = _current_mcp_user.get()
        if user is None:
            raise ToolError("Authentication context missing.")
        return user

    def _session_factory() -> async_sessionmaker[AsyncSession]:
        return fastapi_app.state.session_factory

    def _ollama() -> OllamaClient:
        client = getattr(fastapi_app.state, "ollama_client", None)
        if client is None:
            cfg = fastapi_app.state.settings
            client = OllamaClient(
                base_url=cfg.ollama_url,
                embed_model=cfg.embed_model,
                llm_model=cfg.llm_model,
                embed_dim=cfg.embed_dim,
                llm_num_ctx=cfg.llm_num_ctx,
                embed_timeout=cfg.ollama_embed_timeout_seconds,
                llm_timeout=cfg.ollama_llm_timeout_seconds,
                cache_size=cfg.embed_cache_size,
            )
            fastapi_app.state.ollama_client = client
        return client

    def _is_semantic_enabled() -> bool:
        return bool(getattr(fastapi_app.state, "semantic_enabled", True))

    def _disable_semantic() -> None:
        fastapi_app.state.semantic_enabled = False

    @mcp.tool(
        description=(
            "List child pages under a parent page (or top-level pages if parent_id is omitted). "
            "Returns id, icon, title, child_count, and updated_at."
        )
    )
    async def list_pages(
        parent_id: Annotated[
            str | None,
            Field(description="Parent page UUID, or omit/'root' for top-level pages."),
        ] = None,
        include_trash: Annotated[
            bool,
            Field(description="Whether to include trashed pages."),
        ] = False,
    ) -> str:
        user = _require_user()
        parsed_parent = _parse_optional_parent_id(parent_id)
        async with _session_factory()() as session:
            pages = await pages_service.list_pages(
                session,
                user_id=user.id,
                parent_id=parsed_parent,
                include_trash=include_trash,
            )

        if not pages:
            loc = f"under {parsed_parent}" if parsed_parent else "at top level"
            return f"No pages found {loc}."

        lines: list[str] = []
        for p in pages:
            icon_prefix = f"{p.icon} " if p.icon else ""
            title = p.title or "Untitled"
            trash_tag = " [TRASHED]" if p.deleted_at is not None else ""
            lines.append(
                f"- {icon_prefix}**{title}**{trash_tag} "
                f"(id: `{p.id}`, children: {p.child_count}, updated_at: {_fmt_ts(p.updated_at)})"
            )
        return "\n".join(lines)

    @mcp.tool(
        description="Get an indented outline of the page hierarchy with page IDs."
    )
    async def get_page_tree(
        root_id: Annotated[
            str | None,
            Field(description="Optional root page UUID to start from; omit for full workspace tree."),
        ] = None,
        max_depth: Annotated[
            int,
            Field(description="Maximum nesting depth to return (1-10, default 3).", ge=1, le=10),
        ] = 3,
    ) -> str:
        user = _require_user()
        parsed_root = _parse_optional_parent_id(root_id, "root_id")

        async with _session_factory()() as session:
            all_rows = list(
                (
                    await session.scalars(
                        select(Page)
                        .where(
                            Page.user_id == user.id,
                            Page.purged.is_(False),
                            Page.deleted_at.is_(None),
                        )
                        .order_by(
                            Page.sort_order.asc(),
                            Page.created_at.asc(),
                            Page.id.asc(),
                        )
                    )
                ).all()
            )

        by_id: dict[uuid.UUID, Page] = {p.id: p for p in all_rows}
        children_by_parent: dict[uuid.UUID | None, list[Page]] = {}
        for p in all_rows:
            children_by_parent.setdefault(p.parent_id, []).append(p)

        lines: list[str] = []
        visited: set[uuid.UUID] = set()

        def _walk(node: Page, depth: int) -> None:
            if node.id in visited:
                return
            visited.add(node.id)
            indent = "  " * depth
            icon_prefix = f"{node.icon} " if node.icon else ""
            title = node.title or "Untitled"
            kids = children_by_parent.get(node.id, [])
            more_hint = (
                f", {len(kids)} child(ren) omitted"
                if kids and depth + 1 >= max_depth
                else ""
            )
            lines.append(
                f"{indent}- {icon_prefix}{title} (id: `{node.id}`{more_hint})"
            )
            if depth + 1 < max_depth:
                for child in kids:
                    _walk(child, depth + 1)

        if parsed_root is not None:
            root_page = by_id.get(parsed_root)
            if root_page is None:
                raise ToolError(f"Page '{parsed_root}' not found or is trashed.")
            _walk(root_page, 0)
        else:
            top_pages = children_by_parent.get(None, [])
            if not top_pages:
                return "No active pages found."
            for p in top_pages:
                _walk(p, 0)

        return "\n".join(lines) if lines else "No active pages found."

    @mcp.tool(
        description=(
            "Search the user's notes using hybrid (keyword + semantic), keyword, or semantic search. "
            "Returns ranked matches with page_id, title, heading_path, and snippet."
        )
    )
    async def search_notes(
        query: Annotated[str, Field(description="Search query text.", min_length=1)],
        mode: Annotated[
            Literal["hybrid", "keyword", "semantic"],
            Field(description="Search mode: 'hybrid' (default), 'keyword', or 'semantic'."),
        ] = "hybrid",
        limit: Annotated[
            int,
            Field(description="Maximum results to return (1-50, default 10).", ge=1, le=50),
        ] = 10,
    ) -> str:
        user = _require_user()
        if not query.strip():
            raise ToolError("query must not be empty.")
        async with _session_factory()() as session:
            hits, effective_mode = await search_service.run_search(
                session,
                user_id=user.id,
                query=query,
                mode=mode,
                limit=limit,
                include_trash=False,
                ollama=_ollama(),
                semantic_enabled=_is_semantic_enabled(),
                disable_semantic=_disable_semantic,
            )

        if not hits:
            return f"No matching notes found (mode: {effective_mode})."

        lines: list[str] = [f"Search results (mode: {effective_mode}):", ""]
        for idx, h in enumerate(hits, start=1):
            icon_prefix = f"{h.icon} " if h.icon else ""
            title = h.title or "Untitled"
            heading = " > ".join(h.heading_path) if h.heading_path else "(Top level)"
            lines.append(
                f"{idx}. {icon_prefix}**{title}** (page_id: `{h.page_id}`, score: {h.score:.4f})\n"
                f"   Section: {heading}\n"
                f"   Snippet: {h.snippet}"
            )
        return "\n".join(lines)

    @mcp.tool(
        description=(
            "Read a page's full metadata, children list, and Markdown content. "
            "Optionally include 1-based line numbers."
        )
    )
    async def read_page(
        page_id: Annotated[str, Field(description="UUID of the page to read.")],
        with_line_numbers: Annotated[
            bool,
            Field(description="Prefix each content line with its 1-based line number."),
        ] = False,
    ) -> str:
        user = _require_user()
        page_uuid = _parse_uuid(page_id, "page_id")
        async with _session_factory()() as session:
            try:
                page = await pages_service.get_page(
                    session, user_id=user.id, page_id=page_uuid
                )
            except AppError as exc:
                raise ToolError(exc.message) from exc

            children = await pages_service.list_pages(
                session,
                user_id=user.id,
                parent_id=page_uuid,
                include_trash=page.deleted_at is not None,
            )

        icon_str = page.icon or "none"
        parent_str = str(page.parent_id) if page.parent_id else "root"
        header_lines = [
            f"# {page.title or 'Untitled'}",
            "",
            f"- id: `{page.id}`",
            f"- icon: {icon_str}",
            f"- parent_id: `{parent_str}`",
            f"- rev: {page.rev}",
            f"- is_favorite: {str(page.is_favorite).lower()}",
            f"- updated_at: {_fmt_ts(page.updated_at)}",
        ]
        if page.deleted_at is not None:
            header_lines.append(f"- deleted_at: {_fmt_ts(page.deleted_at)} (TRASHED)")

        if children:
            header_lines.append("- children:")
            for ch in children:
                c_icon = f"{ch.icon} " if ch.icon else ""
                header_lines.append(
                    f"  - {c_icon}{ch.title or 'Untitled'} (id: `{ch.id}`)"
                )
        else:
            header_lines.append("- children: none")

        body = page.content
        if with_line_numbers and body:
            numbered = [
                f"{idx}: {ln}" for idx, ln in enumerate(body.splitlines(), start=1)
            ]
            body = "\n".join(numbered)

        header_lines.extend(["", "## Content", "", body if body else "(empty)"])
        return "\n".join(header_lines)

    @mcp.tool(
        description="Create a new Markdown note page. Returns the created page's id and rev."
    )
    async def create_page(
        title: Annotated[str, Field(description="Page title (max 500 chars).")],
        content: Annotated[
            str,
            Field(description="Markdown content following §3 subset."),
        ] = "",
        parent_id: Annotated[
            str | None,
            Field(description="Optional parent page UUID (omit for top-level page)."),
        ] = None,
        icon: Annotated[
            str | None,
            Field(description="Optional single emoji icon."),
        ] = None,
    ) -> str:
        user = _require_user()
        parsed_parent = _parse_optional_parent_id(parent_id)
        now = now_utc_ms()
        new_id = uuid.uuid4()

        async with _session_factory()() as session:
            async with session.begin():
                sort_order = await _next_append_sort_order(
                    session, user_id=user.id, parent_id=parsed_parent
                )
                change = SyncChangeIn(
                    id=new_id,
                    base_rev=0,
                    parent_id=parsed_parent,
                    title=title,
                    icon=icon,
                    content=canonical_content(content),
                    sort_order=sort_order,
                    is_favorite=False,
                    created_at=now,
                    updated_at=now,
                    deleted_at=None,
                    purged=False,
                )
                res = await pages_service.apply_change(
                    session,
                    user_id=user.id,
                    change=change,
                    source="mcp",
                    device_id=None,
                )
                if res.status == "rejected" or res.page is None:
                    raise ToolError(res.error or "Failed to create page.")

        p = res.page
        return (
            f"Created page **{p.title or 'Untitled'}**.\n"
            f"- id: `{p.id}`\n"
            f"- rev: {p.rev}\n"
            f"- seq: {p.seq}"
        )

    @mcp.tool(
        description=(
            "Replace one or more fields of an existing page (`title`, `content`, `icon`, `is_favorite`). "
            "Pass `expected_rev` to prevent overwriting concurrent edits."
        )
    )
    async def update_page(
        page_id: Annotated[str, Field(description="UUID of the page to update.")],
        title: Annotated[str | None, Field(description="New page title.")] = None,
        content: Annotated[str | None, Field(description="Full replacement Markdown content.")] = None,
        icon: Annotated[
            str | None,
            Field(description="New emoji icon (pass empty string '' to clear)."),
        ] = None,
        is_favorite: Annotated[bool | None, Field(description="Favorite flag.")] = None,
        expected_rev: Annotated[
            int | None,
            Field(description="Expected current server rev; rejects if stale.", ge=1),
        ] = None,
    ) -> str:
        user = _require_user()
        page_uuid = _parse_uuid(page_id, "page_id")
        if title is None and content is None and icon is None and is_favorite is None:
            raise ToolError(
                "Provide at least one field to update (title, content, icon, or is_favorite)."
            )

        now = now_utc_ms()
        async with _session_factory()() as session:
            async with session.begin():
                existing = await session.scalar(
                    select(Page)
                    .where(
                        Page.id == page_uuid,
                        Page.user_id == user.id,
                        Page.purged.is_(False),
                    )
                    .with_for_update()
                )
                if existing is None:
                    raise ToolError(f"Page '{page_uuid}' not found.")

                if expected_rev is not None and expected_rev != existing.rev:
                    raise ToolError(
                        f"Revision mismatch: expected rev {expected_rev}, "
                        f"but current server rev is {existing.rev}. "
                        f"Call read_page again before retrying."
                    )

                new_icon = (
                    existing.icon
                    if icon is None
                    else (None if icon == "" else icon)
                )
                change = SyncChangeIn(
                    id=existing.id,
                    base_rev=existing.rev,
                    parent_id=existing.parent_id,
                    title=existing.title if title is None else title,
                    icon=new_icon,
                    content=existing.content if content is None else canonical_content(content),
                    sort_order=existing.sort_order,
                    is_favorite=(
                        existing.is_favorite if is_favorite is None else is_favorite
                    ),
                    created_at=existing.created_at,
                    updated_at=now,
                    deleted_at=existing.deleted_at,
                    purged=False,
                )
                res = await pages_service.apply_change(
                    session,
                    user_id=user.id,
                    change=change,
                    source="mcp",
                    device_id=None,
                )
                if res.status == "rejected" or res.page is None:
                    raise ToolError(res.error or "Failed to update page.")

        p = res.page
        return (
            f"Updated page **{p.title or 'Untitled'}**.\n"
            f"- id: `{p.id}`\n"
            f"- rev: {p.rev}\n"
            f"- seq: {p.seq}"
        )

    @mcp.tool(
        description=(
            "Apply atomic exact find-and-replace edits in order to a page's Markdown content. "
            "Each `old_text` must match exactly once; otherwise no edits are applied."
        )
    )
    async def edit_page(
        page_id: Annotated[str, Field(description="UUID of the page to edit.")],
        edits: Annotated[
            list[EditOperation],
            Field(description="Ordered list of {old_text, new_text} replacements.", min_length=1),
        ],
        expected_rev: Annotated[
            int | None,
            Field(description="Expected current server rev; rejects if stale.", ge=1),
        ] = None,
    ) -> str:
        user = _require_user()
        page_uuid = _parse_uuid(page_id, "page_id")
        if not edits:
            raise ToolError("edits must contain at least one {old_text, new_text} item.")

        now = now_utc_ms()
        async with _session_factory()() as session:
            async with session.begin():
                existing = await session.scalar(
                    select(Page)
                    .where(
                        Page.id == page_uuid,
                        Page.user_id == user.id,
                        Page.purged.is_(False),
                    )
                    .with_for_update()
                )
                if existing is None:
                    raise ToolError(f"Page '{page_uuid}' not found.")

                if expected_rev is not None and expected_rev != existing.rev:
                    raise ToolError(
                        f"Revision mismatch: expected rev {expected_rev}, "
                        f"but current server rev is {existing.rev}. "
                        f"Call read_page again before retrying."
                    )

                working = existing.content
                for idx, op in enumerate(edits, start=1):
                    if not op.old_text:
                        raise ToolError(
                            f"Edit {idx} failed: old_text must not be empty. No edits applied."
                        )
                    matches = working.count(op.old_text)
                    if matches == 0:
                        raise ToolError(
                            f"Edit {idx} failed: old_text not found. No edits applied."
                        )
                    if matches > 1:
                        raise ToolError(
                            f"Edit {idx} failed: matches {matches} times, add more context. "
                            "No edits applied."
                        )
                    working = working.replace(op.old_text, op.new_text, 1)

                change = SyncChangeIn(
                    id=existing.id,
                    base_rev=existing.rev,
                    parent_id=existing.parent_id,
                    title=existing.title,
                    icon=existing.icon,
                    content=canonical_content(working),
                    sort_order=existing.sort_order,
                    is_favorite=existing.is_favorite,
                    created_at=existing.created_at,
                    updated_at=now,
                    deleted_at=existing.deleted_at,
                    purged=False,
                )
                res = await pages_service.apply_change(
                    session,
                    user_id=user.id,
                    change=change,
                    source="mcp",
                    device_id=None,
                )
                if res.status == "rejected" or res.page is None:
                    raise ToolError(res.error or "Failed to edit page.")

        p = res.page
        return (
            f"Applied {len(edits)} edit(s) to **{p.title or 'Untitled'}**.\n"
            f"- id: `{p.id}`\n"
            f"- rev: {p.rev}\n"
            f"- seq: {p.seq}"
        )

    @mcp.tool(
        description=(
            "Append Markdown content to the end of a page, or to the end of a specific heading section."
        )
    )
    async def append_to_page(
        page_id: Annotated[str, Field(description="UUID of the page.")],
        content: Annotated[str, Field(description="Markdown content to append.")],
        under_heading: Annotated[
            str | None,
            Field(description="Optional heading title; appends at the end of that section."),
        ] = None,
    ) -> str:
        user = _require_user()
        page_uuid = _parse_uuid(page_id, "page_id")
        now = now_utc_ms()

        async with _session_factory()() as session:
            async with session.begin():
                existing = await session.scalar(
                    select(Page)
                    .where(
                        Page.id == page_uuid,
                        Page.user_id == user.id,
                        Page.purged.is_(False),
                    )
                    .with_for_update()
                )
                if existing is None:
                    raise ToolError(f"Page '{page_uuid}' not found.")

                updated_content = _append_content_text(
                    existing.content, content, under_heading
                )
                change = SyncChangeIn(
                    id=existing.id,
                    base_rev=existing.rev,
                    parent_id=existing.parent_id,
                    title=existing.title,
                    icon=existing.icon,
                    content=canonical_content(updated_content),
                    sort_order=existing.sort_order,
                    is_favorite=existing.is_favorite,
                    created_at=existing.created_at,
                    updated_at=now,
                    deleted_at=existing.deleted_at,
                    purged=False,
                )
                res = await pages_service.apply_change(
                    session,
                    user_id=user.id,
                    change=change,
                    source="mcp",
                    device_id=None,
                )
                if res.status == "rejected" or res.page is None:
                    raise ToolError(res.error or "Failed to append to page.")

        p = res.page
        return (
            f"Appended content to **{p.title or 'Untitled'}**.\n"
            f"- id: `{p.id}`\n"
            f"- rev: {p.rev}\n"
            f"- seq: {p.seq}"
        )

    @mcp.tool(
        description=(
            "Move a page to a new parent (or top level if new_parent_id is null) "
            "and optionally place it right after a specific sibling."
        )
    )
    async def move_page(
        page_id: Annotated[str, Field(description="UUID of the page to move.")],
        new_parent_id: Annotated[
            str | None,
            Field(description="New parent page UUID, or null/omit for top level."),
        ] = None,
        after_page_id: Annotated[
            str | None,
            Field(description="Optional sibling UUID under new_parent_id to place this page after."),
        ] = None,
    ) -> str:
        user = _require_user()
        page_uuid = _parse_uuid(page_id, "page_id")
        target_parent = _parse_optional_parent_id(new_parent_id, "new_parent_id")
        after_uuid = (
            _parse_uuid(after_page_id, "after_page_id")
            if after_page_id is not None and after_page_id.strip() != ""
            else None
        )
        now = now_utc_ms()

        async with _session_factory()() as session:
            async with session.begin():
                existing = await session.scalar(
                    select(Page)
                    .where(
                        Page.id == page_uuid,
                        Page.user_id == user.id,
                        Page.purged.is_(False),
                    )
                    .with_for_update()
                )
                if existing is None:
                    raise ToolError(f"Page '{page_uuid}' not found.")

                parent_filter = (
                    Page.parent_id == target_parent
                    if target_parent is not None
                    else Page.parent_id.is_(None)
                )
                siblings = list(
                    (
                        await session.scalars(
                            select(Page)
                            .where(
                                Page.user_id == user.id,
                                parent_filter,
                                Page.id != page_uuid,
                                Page.purged.is_(False),
                                Page.deleted_at.is_(None),
                            )
                            .order_by(
                                Page.sort_order.asc(),
                                Page.created_at.asc(),
                                Page.id.asc(),
                            )
                        )
                    ).all()
                )

                if after_uuid is not None:
                    after_idx = next(
                        (i for i, s in enumerate(siblings) if s.id == after_uuid),
                        None,
                    )
                    if after_idx is None:
                        raise ToolError(
                            f"after_page_id '{after_uuid}' was not found among active siblings "
                            f"under parent '{target_parent or 'root'}'."
                        )
                    a = float(siblings[after_idx].sort_order)
                    if after_idx + 1 < len(siblings):
                        b = float(siblings[after_idx + 1].sort_order)
                        mid = (a + b) / 2.0
                        new_sort_order = mid if (a < mid < b) else (a + 1.0)
                    else:
                        new_sort_order = a + 1024.0
                elif siblings:
                    new_sort_order = float(siblings[-1].sort_order) + 1024.0
                else:
                    new_sort_order = 1024.0

                change = SyncChangeIn(
                    id=existing.id,
                    base_rev=existing.rev,
                    parent_id=target_parent,
                    title=existing.title,
                    icon=existing.icon,
                    content=existing.content,
                    sort_order=new_sort_order,
                    is_favorite=existing.is_favorite,
                    created_at=existing.created_at,
                    updated_at=now,
                    deleted_at=existing.deleted_at,
                    purged=False,
                )
                res = await pages_service.apply_change(
                    session,
                    user_id=user.id,
                    change=change,
                    source="mcp",
                    device_id=None,
                )
                if res.status == "rejected" or res.page is None:
                    raise ToolError(res.error or "Failed to move page.")

        p = res.page
        return (
            f"Moved page **{p.title or 'Untitled'}**.\n"
            f"- id: `{p.id}`\n"
            f"- parent_id: `{p.parent_id or 'root'}`\n"
            f"- sort_order: {p.sort_order}\n"
            f"- rev: {p.rev}"
        )

    @mcp.tool(
        description=(
            "Move a page to Trash, or permanently delete it and its descendants when permanent=true."
        )
    )
    async def delete_page(
        page_id: Annotated[str, Field(description="UUID of the page to delete.")],
        permanent: Annotated[
            bool,
            Field(description="If true, permanently purge the page and its subtree."),
        ] = False,
    ) -> str:
        user = _require_user()
        page_uuid = _parse_uuid(page_id, "page_id")
        now = now_utc_ms()

        async with _session_factory()() as session:
            async with session.begin():
                existing = await session.scalar(
                    select(Page)
                    .where(
                        Page.id == page_uuid,
                        Page.user_id == user.id,
                        Page.purged.is_(False),
                    )
                    .with_for_update()
                )
                if existing is None:
                    raise ToolError(f"Page '{page_uuid}' not found.")

                title_before = existing.title or "Untitled"
                change = SyncChangeIn(
                    id=existing.id,
                    base_rev=existing.rev,
                    parent_id=existing.parent_id,
                    title=existing.title,
                    icon=existing.icon,
                    content=existing.content,
                    sort_order=existing.sort_order,
                    is_favorite=existing.is_favorite,
                    created_at=existing.created_at,
                    updated_at=now,
                    deleted_at=existing.deleted_at or now,
                    purged=permanent,
                )
                res = await pages_service.apply_change(
                    session,
                    user_id=user.id,
                    change=change,
                    source="mcp",
                    device_id=None,
                )
                if res.status == "rejected" or res.page is None:
                    raise ToolError(res.error or "Failed to delete page.")

        p = res.page
        action_word = "Permanently purged" if permanent else "Moved to Trash"
        return (
            f"{action_word} page **{title_before}**.\n"
            f"- id: `{p.id}`\n"
            f"- rev: {p.rev}\n"
            f"- purged: {str(p.purged).lower()}"
        )

    @mcp.tool(description="Restore a trashed page from Trash.")
    async def restore_page(
        page_id: Annotated[str, Field(description="UUID of the trashed page to restore.")],
    ) -> str:
        user = _require_user()
        page_uuid = _parse_uuid(page_id, "page_id")
        now = now_utc_ms()

        async with _session_factory()() as session:
            async with session.begin():
                existing = await session.scalar(
                    select(Page)
                    .where(Page.id == page_uuid, Page.user_id == user.id)
                    .with_for_update()
                )
                if existing is None:
                    raise ToolError(f"Page '{page_uuid}' not found.")
                if existing.purged:
                    raise ToolError(
                        f"Page '{page_uuid}' has been permanently purged and cannot be restored."
                    )
                if existing.deleted_at is None:
                    return (
                        f"Page **{existing.title or 'Untitled'}** is already active "
                        f"(id: `{existing.id}`, rev: {existing.rev})."
                    )

                change = SyncChangeIn(
                    id=existing.id,
                    base_rev=existing.rev,
                    parent_id=existing.parent_id,
                    title=existing.title,
                    icon=existing.icon,
                    content=existing.content,
                    sort_order=existing.sort_order,
                    is_favorite=existing.is_favorite,
                    created_at=existing.created_at,
                    updated_at=now,
                    deleted_at=None,
                    purged=False,
                )
                res = await pages_service.apply_change(
                    session,
                    user_id=user.id,
                    change=change,
                    source="mcp",
                    device_id=None,
                )
                if res.status == "rejected" or res.page is None:
                    raise ToolError(res.error or "Failed to restore page.")

        p = res.page
        return (
            f"Restored page **{p.title or 'Untitled'}**.\n"
            f"- id: `{p.id}`\n"
            f"- rev: {p.rev}\n"
            f"- seq: {p.seq}"
        )

    @mcp.tool(description="List the most recently updated active pages.")
    async def list_recent(
        limit: Annotated[
            int,
            Field(description="Number of recent pages to return (1-50, default 10).", ge=1, le=50),
        ] = 10,
    ) -> str:
        user = _require_user()
        sql = text(
            """
            WITH RECURSIVE active_pages AS (
                SELECT id FROM pages
                WHERE user_id = :user_id AND parent_id IS NULL AND purged IS FALSE AND deleted_at IS NULL
                UNION ALL
                SELECT p.id FROM pages p
                JOIN active_pages ap ON p.parent_id = ap.id
                WHERE p.user_id = :user_id AND p.purged IS FALSE AND p.deleted_at IS NULL
            )
            SELECT p.id, p.title, p.icon, p.updated_at, p.rev
            FROM pages p
            WHERE p.id IN (SELECT id FROM active_pages)
            ORDER BY p.updated_at DESC, p.seq DESC
            LIMIT :limit
            """
        )
        async with _session_factory()() as session:
            rows = (
                await session.execute(sql, {"user_id": user.id, "limit": limit})
            ).all()

        if not rows:
            return "No active pages found."

        lines = [
            f"- {(r.icon + ' ') if r.icon else ''}**{r.title or 'Untitled'}** "
            f"(id: `{r.id}`, rev: {r.rev}, updated_at: {_fmt_ts(r.updated_at)})"
            for r in rows
        ]
        return "\n".join(lines)

    @mcp.tool(description="Find pages semantically related to a given page.")
    async def find_related(
        page_id: Annotated[str, Field(description="UUID of the reference page.")],
        limit: Annotated[
            int,
            Field(description="Maximum related pages to return (1-20, default 5).", ge=1, le=20),
        ] = 5,
    ) -> str:
        user = _require_user()
        page_uuid = _parse_uuid(page_id, "page_id")
        async with _session_factory()() as session:
            try:
                results = await search_service.find_related_pages(
                    session,
                    user_id=user.id,
                    page_id=page_uuid,
                    limit=limit,
                    ollama=_ollama(),
                    semantic_enabled=_is_semantic_enabled(),
                    disable_semantic=_disable_semantic,
                )
            except AppError as exc:
                raise ToolError(exc.message) from exc

        if not results:
            return f"No related pages found for `{page_uuid}`."

        lines: list[str] = []
        for idx, r in enumerate(results, start=1):
            icon_prefix = f"{r.icon} " if r.icon else ""
            heading = " > ".join(r.heading_path) if r.heading_path else "(Top level)"
            lines.append(
                f"{idx}. {icon_prefix}**{r.title or 'Untitled'}** "
                f"(page_id: `{r.page_id}`, score: {r.score:.4f})\n"
                f"   Section: {heading}\n"
                f"   Snippet: {r.snippet}"
            )
        return "\n".join(lines)

    @mcp.tool(
        description=(
            "Ask a natural-language question answered strictly from the user's notes (RAG) with citations. "
            "Optionally scope the search to a page and its subtree."
        )
    )
    async def ask_notes(
        question: Annotated[str, Field(description="Question to answer from the notes.", min_length=1)],
        page_id: Annotated[
            str | None,
            Field(description="Optional page UUID to scope the question to its subtree."),
        ] = None,
    ) -> str:
        user = _require_user()
        if not question.strip():
            raise ToolError("question must not be empty.")
        scoped_page = (
            _parse_uuid(page_id, "page_id")
            if page_id is not None and page_id.strip() != ""
            else None
        )
        cfg = fastapi_app.state.settings
        async with _session_factory()() as session:
            try:
                resp = await ai_service.ask_notes(
                    session,
                    user_id=user.id,
                    question=question.strip(),
                    page_id=scoped_page,
                    limit=8,
                    ollama=_ollama(),
                    settings=cfg,
                    semantic_enabled=_is_semantic_enabled(),
                    disable_semantic=_disable_semantic,
                )
            except AppError as exc:
                raise ToolError(exc.message) from exc

        out_lines = [resp.answer, "", f"Model: {resp.model}"]
        if resp.sources:
            out_lines.append("")
            out_lines.append("Sources:")
            for idx, src in enumerate(resp.sources, start=1):
                heading = " > ".join(src.heading_path) if src.heading_path else "(Top level)"
                out_lines.append(
                    f"[{idx}] **{src.title or 'Untitled'}** (page_id: `{src.page_id}`, section: {heading})"
                )
        return "\n".join(out_lines)

    mcp_subapp = mcp.streamable_http_app()
    mcp_asgi = McpAuthASGIApp(fastapi_app=fastapi_app, mcp_app=mcp_subapp)
    return mcp, mcp_asgi
