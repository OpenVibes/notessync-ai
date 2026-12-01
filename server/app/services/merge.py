from __future__ import annotations

from dataclasses import dataclass
from datetime import datetime
from typing import Any

import merge3

from app.schemas import normalize_utc_ms


@dataclass(frozen=True)
class FieldSnapshot:
    parent_id: Any
    title: str
    icon: str | None
    sort_order: float
    is_favorite: bool
    deleted_at: datetime | None
    purged: bool


def _norm_value(val: Any) -> Any:
    if isinstance(val, datetime):
        return normalize_utc_ms(val)
    return val


def merge_scalar_fields(
    *,
    base: FieldSnapshot,
    server: FieldSnapshot,
    client: FieldSnapshot,
    server_updated_at: datetime,
    client_updated_at: datetime,
) -> FieldSnapshot:
    """Merge scalar page metadata per CONTRACT.md §5.2."""
    server_ts = normalize_utc_ms(server_updated_at)
    client_ts = normalize_utc_ms(client_updated_at)
    client_newer = client_ts > server_ts

    merged: dict[str, Any] = {}
    for field in (
        "parent_id",
        "title",
        "icon",
        "sort_order",
        "is_favorite",
        "deleted_at",
        "purged",
    ):
        base_val = getattr(base, field)
        server_val = getattr(server, field)
        client_val = getattr(client, field)

        norm_base = _norm_value(base_val)
        norm_server = _norm_value(server_val)
        norm_client = _norm_value(client_val)

        client_changed = norm_client != norm_base
        server_changed = norm_server != norm_base

        if not client_changed:
            merged[field] = server_val
        elif not server_changed:
            merged[field] = client_val
        elif norm_client == norm_server:
            merged[field] = server_val
        else:
            merged[field] = client_val if client_newer else server_val

    # Purged pages can never be un-purged.
    if server.purged or client.purged:
        merged["purged"] = bool(merged["purged"] or server.purged)

    return FieldSnapshot(**merged)


def canonical_content(text: str) -> str:
    """Contract §3 ending: non-empty content ends with exactly one newline; empty content is ""."""
    body = text.replace("\r\n", "\n").rstrip("\n")
    return body + "\n" if body.strip() else ""


def _with_final_newline(text: str) -> str:
    return text if not text or text.endswith("\n") else text + "\n"


def three_way_merge_content(
    base: str,
    ours: str,
    theirs: str,
) -> tuple[str, bool]:
    """Line-based three-way merge using merge3.

    Returns (merged_text, has_conflict). When has_conflict is True,
    merged_text is `ours` (server's content).

    A missing final newline is not treated as a change of the last line: otherwise content written
    without one (older MCP writes, scripts) conflicts with every client edit, because the clients'
    serializers always end the text with a newline.
    """
    base, ours, theirs = (_with_final_newline(t) for t in (base, ours, theirs))
    if theirs == base:
        return ours, False
    if ours == base:
        return theirs, False
    if ours == theirs:
        return ours, False

    base_lines = base.splitlines(keepends=True)
    ours_lines = ours.splitlines(keepends=True)
    theirs_lines = theirs.splitlines(keepends=True)

    m3 = merge3.Merge3(base_lines, ours_lines, theirs_lines)
    merged_chunks: list[str] = []
    for group in m3.merge_groups():
        kind = group[0]
        if kind == "conflict":
            # group = ('conflict', base_lines, a_lines, b_lines)
            if group[2] == group[3]:
                merged_chunks.extend(group[2])
            else:
                return ours, True
        else:
            merged_chunks.extend(group[1])

    return "".join(merged_chunks), False
