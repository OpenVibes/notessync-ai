from __future__ import annotations

import hashlib
import re
from dataclasses import dataclass
from typing import Literal

DEFAULT_TARGET_CHARS = 1200
DEFAULT_MAX_CHARS = 2000
DEFAULT_OVERLAP_CHARS = 150

_HEADING_RE = re.compile(r"^(#{1,3}) (.*)$")
_FENCE_OPEN_RE = re.compile(r"^(```+|~~~+)(.*)$")
_TODO_RE = re.compile(r"^( *)- \[([ xX])\](?: (.*)|$)$")
_BULLET_RE = re.compile(r"^( *)- (.*)$")
_NUMBERED_RE = re.compile(r"^( *)(\d+)\. (.*)$")
_IMAGE_RE = re.compile(r"^!\[([^\]]*)\]\(([^)]*)\)$")
_CALLOUT_HEADER_RE = re.compile(
    r"^\[!(NOTE|TIP|IMPORTANT|WARNING|CAUTION)\]\s*$", re.IGNORECASE
)


@dataclass(frozen=True)
class HeadingBlock:
    level: int
    text: str
    start: int
    end: int


@dataclass(frozen=True)
class ParagraphBlock:
    lines: tuple[str, ...]
    start: int
    end: int


@dataclass(frozen=True)
class ListItem:
    kind: Literal["bullet", "numbered", "todo"]
    indent: int
    text: str
    checked: bool = False
    number: int = 1
    start: int = 0
    end: int = 0


@dataclass(frozen=True)
class ListBlock:
    items: tuple[ListItem, ...]
    start: int
    end: int


@dataclass(frozen=True)
class QuoteBlock:
    lines: tuple[str, ...]
    start: int
    end: int


@dataclass(frozen=True)
class CalloutBlock:
    kind: str
    lines: tuple[str, ...]
    start: int
    end: int


@dataclass(frozen=True)
class CodeBlock:
    fence: str
    lang: str
    code: str
    start: int
    end: int


@dataclass(frozen=True)
class DividerBlock:
    start: int
    end: int


@dataclass(frozen=True)
class ImageBlock:
    alt: str
    url: str
    start: int
    end: int


MarkdownBlock = (
    HeadingBlock
    | ParagraphBlock
    | ListBlock
    | QuoteBlock
    | CalloutBlock
    | CodeBlock
    | DividerBlock
    | ImageBlock
)


@dataclass(frozen=True)
class TextChunk:
    chunk_index: int
    heading_path: list[str]
    text: str
    char_start: int
    char_end: int
    embed_text: str
    content_hash: str


def _iter_lines_with_offsets(text: str) -> list[tuple[str, int, int]]:
    """Split text into (line_without_newline, start_offset, end_offset)."""
    if not text:
        return []
    result: list[tuple[str, int, int]] = []
    pos = 0
    for raw_line in text.splitlines(keepends=True):
        stripped_nl = raw_line.rstrip("\r\n")
        start = pos
        end = pos + len(stripped_nl)
        result.append((stripped_nl, start, end))
        pos += len(raw_line)
    return result


def _parse_list_item(line: str, start: int, end: int) -> ListItem | None:
    todo_match = _TODO_RE.match(line)
    if todo_match:
        return ListItem(
            kind="todo",
            indent=len(todo_match.group(1)),
            checked=todo_match.group(2).lower() == "x",
            text=(todo_match.group(3) or "").rstrip(),
            start=start,
            end=end,
        )
    bullet_match = _BULLET_RE.match(line)
    if bullet_match:
        return ListItem(
            kind="bullet",
            indent=len(bullet_match.group(1)),
            text=bullet_match.group(2).rstrip(),
            start=start,
            end=end,
        )
    num_match = _NUMBERED_RE.match(line)
    if num_match:
        return ListItem(
            kind="numbered",
            indent=len(num_match.group(1)),
            number=int(num_match.group(2)),
            text=num_match.group(3).rstrip(),
            start=start,
            end=end,
        )
    return None


def _is_block_starter(line: str) -> bool:
    return bool(
        line.strip() == ""
        or _HEADING_RE.match(line)
        or _FENCE_OPEN_RE.match(line)
        or line.rstrip() == "---"
        or line.startswith(">")
        or _TODO_RE.match(line)
        or _BULLET_RE.match(line)
        or _NUMBERED_RE.match(line)
        or _IMAGE_RE.match(line.rstrip())
    )


def _strip_quote_prefix(line: str) -> str:
    if line.startswith("> "):
        return line[2:]
    if line.startswith(">"):
        return line[1:]
    return line


def parse_markdown(content: str) -> list[MarkdownBlock]:
    """Parse CONTRACT §3 Markdown subset into blocks preserving offsets."""
    lines = _iter_lines_with_offsets(content)
    blocks: list[MarkdownBlock] = []
    i = 0
    n = len(lines)

    while i < n:
        line, start, end = lines[i]
        if line.strip() == "":
            i += 1
            continue

        # Code fence (content inside is never parsed)
        fence_match = _FENCE_OPEN_RE.match(line)
        if fence_match:
            fence_seq = fence_match.group(1)
            fence_char = fence_seq[0]
            fence_len = len(fence_seq)
            lang = fence_match.group(2).strip()
            code_lines: list[str] = []
            j = i + 1
            close_end = end
            while j < n:
                cand_line, _, cand_end = lines[j]
                stripped = cand_line.strip()
                if len(stripped) >= fence_len and set(stripped) == {fence_char}:
                    close_end = cand_end
                    j += 1
                    break
                code_lines.append(cand_line)
                close_end = cand_end
                j += 1
            blocks.append(
                CodeBlock(
                    fence=fence_seq,
                    lang=lang,
                    code="\n".join(code_lines),
                    start=start,
                    end=close_end,
                )
            )
            i = j
            continue

        # Heading 1/2/3
        heading_match = _HEADING_RE.match(line)
        if heading_match:
            blocks.append(
                HeadingBlock(
                    level=len(heading_match.group(1)),
                    text=heading_match.group(2).rstrip(),
                    start=start,
                    end=end,
                )
            )
            i += 1
            continue

        # Divider
        if line.rstrip() == "---":
            blocks.append(DividerBlock(start=start, end=end))
            i += 1
            continue

        # Image on its own line
        img_match = _IMAGE_RE.match(line.rstrip())
        if img_match:
            blocks.append(
                ImageBlock(
                    alt=img_match.group(1),
                    url=img_match.group(2),
                    start=start,
                    end=end,
                )
            )
            i += 1
            continue

        # Quote / Callout
        if line.startswith(">"):
            q_lines: list[str] = []
            q_end = end
            j = i
            while j < n and lines[j][0].startswith(">"):
                q_lines.append(_strip_quote_prefix(lines[j][0]).rstrip())
                q_end = lines[j][2]
                j += 1
            callout_match = _CALLOUT_HEADER_RE.match(q_lines[0]) if q_lines else None
            if callout_match:
                blocks.append(
                    CalloutBlock(
                        kind=callout_match.group(1).upper(),
                        lines=tuple(q_lines[1:]),
                        start=start,
                        end=q_end,
                    )
                )
            else:
                blocks.append(QuoteBlock(lines=tuple(q_lines), start=start, end=q_end))
            i = j
            continue

        # Consecutive list items (bulleted, numbered, to-do) not separated by blank lines
        first_item = _parse_list_item(line, start, end)
        if first_item is not None:
            items: list[ListItem] = [first_item]
            l_end = end
            j = i + 1
            while j < n:
                nxt_line, nxt_start, nxt_end = lines[j]
                if nxt_line.strip() == "":
                    break
                nxt_item = _parse_list_item(nxt_line, nxt_start, nxt_end)
                if nxt_item is None:
                    break
                items.append(nxt_item)
                l_end = nxt_end
                j += 1
            blocks.append(ListBlock(items=tuple(items), start=start, end=l_end))
            i = j
            continue

        # Paragraph (consecutive non-blank lines that don't start another block)
        p_lines: list[str] = [line.rstrip()]
        p_end = end
        j = i + 1
        while j < n and not _is_block_starter(lines[j][0]):
            p_lines.append(lines[j][0].rstrip())
            p_end = lines[j][2]
            j += 1
        blocks.append(ParagraphBlock(lines=tuple(p_lines), start=start, end=p_end))
        i = j

    return blocks


@dataclass
class _ListLevel:
    raw_indent: int
    out_indent: int
    last_kind: str | None = None
    counter: int = 0


def _serialize_list_run(items: tuple[ListItem, ...], *, renumber: bool) -> list[str]:
    levels: list[_ListLevel] = []
    out_lines: list[str] = []

    for item in items:
        if not levels:
            levels.append(_ListLevel(raw_indent=item.indent, out_indent=0))
        elif item.indent > levels[-1].raw_indent:
            parent = levels[-1]
            step = 3 if parent.last_kind == "numbered" else 2
            levels.append(
                _ListLevel(raw_indent=item.indent, out_indent=parent.out_indent + step)
            )
        elif item.indent < levels[-1].raw_indent:
            while len(levels) > 1 and levels[-1].raw_indent > item.indent:
                levels.pop()

        cur = levels[-1]
        prefix = " " * cur.out_indent
        if item.kind == "numbered":
            if cur.last_kind != "numbered":
                cur.counter = 0
            cur.counter += 1
            num = cur.counter if renumber else item.number
            line = f"{prefix}{num}. {item.text}"
        elif item.kind == "todo":
            cur.counter = 0
            mark = "x" if item.checked else " "
            line = f"{prefix}- [{mark}] {item.text}"
        else:
            cur.counter = 0
            line = f"{prefix}- {item.text}"

        cur.last_kind = item.kind
        out_lines.append(line.rstrip())

    return out_lines


def _serialize_single_block(block: MarkdownBlock) -> str:
    if isinstance(block, HeadingBlock):
        return f"{'#' * block.level} {block.text}".rstrip()
    if isinstance(block, ParagraphBlock):
        return "\n".join(ln.rstrip() for ln in block.lines)
    if isinstance(block, ListBlock):
        return "\n".join(_serialize_list_run(block.items, renumber=True))
    if isinstance(block, QuoteBlock):
        return "\n".join((f"> {ln}" if ln else ">").rstrip() for ln in block.lines)
    if isinstance(block, CalloutBlock):
        header = f"> [!{block.kind}]"
        body = [(f"> {ln}" if ln else ">").rstrip() for ln in block.lines]
        return "\n".join([header, *body])
    if isinstance(block, CodeBlock):
        header = f"{block.fence}{block.lang}" if block.lang else block.fence
        if block.code:
            return f"{header}\n{block.code}\n{block.fence}"
        return f"{header}\n{block.fence}"
    if isinstance(block, DividerBlock):
        return "---"
    if isinstance(block, ImageBlock):
        return f"![{block.alt}]({block.url})"
    raise TypeError(f"Unsupported block type: {type(block)!r}")


def serialize_markdown(blocks: list[MarkdownBlock]) -> str:
    """Canonical §3 serializer: round-trips fixtures byte-for-byte."""
    if not blocks:
        return ""
    return "\n\n".join(_serialize_single_block(blk) for blk in blocks) + "\n"


def build_embed_text(title: str, heading_path: list[str], chunk_text: str) -> str:
    """Build embedding input string per CONTRACT §6.1."""
    clean_title = title.strip()
    parts: list[str] = []
    if clean_title:
        parts.append(clean_title)
    parts.extend(h.strip() for h in heading_path if h.strip())
    header = " > ".join(parts)
    if header and chunk_text:
        return f"{header}\n\n{chunk_text}"
    if header:
        return header
    return chunk_text


def compute_content_hash(embed_text: str) -> str:
    return hashlib.sha256(embed_text.encode("utf-8")).hexdigest()


@dataclass(frozen=True)
class _ChunkAtom:
    text: str
    list_run_id: int | None
    is_code_fence: bool
    start: int
    end: int


def _split_long_plain_text(text: str, max_chars: int, overlap_chars: int) -> list[str]:
    """Split an oversized non-code block (> max_chars) at line/sentence/word boundaries."""
    if len(text) <= max_chars:
        return [text]

    pieces: list[str] = []
    pos = 0
    n = len(text)
    while pos < n:
        end = min(pos + max_chars, n)
        if end < n:
            window = text[pos:end]
            split_at = window.rfind("\n")
            if split_at < max_chars // 3:
                for sep in (". ", "! ", "? "):
                    cand = window.rfind(sep)
                    if cand >= max_chars // 3:
                        split_at = cand + 1
                        break
            if split_at < max_chars // 3:
                cand_ws = window.rfind(" ")
                if cand_ws >= max_chars // 3:
                    split_at = cand_ws
            if split_at > 0:
                end = pos + split_at
        piece = text[pos:end].strip()
        if piece:
            pieces.append(piece)
        if end >= n:
            break
        next_pos = max(pos + 1, end - overlap_chars)
        if next_pos > pos and next_pos < end:
            ws = text.find(" ", next_pos, end)
            if ws != -1 and ws + 1 < end:
                next_pos = ws + 1
        pos = next_pos
    return pieces


def _split_oversized_code_block(block: CodeBlock, max_chars: int) -> list[str]:
    """Split a single code fence that exceeds max_chars at newline boundaries."""
    header = f"{block.fence}{block.lang}" if block.lang else block.fence
    footer = block.fence
    overhead = len(header) + len(footer) + 2
    max_body = max(64, max_chars - overhead)

    raw_lines = block.code.split("\n")
    lines: list[str] = []
    for ln in raw_lines:
        if len(ln) <= max_body:
            lines.append(ln)
        else:
            for k in range(0, len(ln), max_body):
                lines.append(ln[k : k + max_body])

    chunks: list[str] = []
    cur: list[str] = []
    cur_len = 0
    for ln in lines:
        add_len = len(ln) + (1 if cur else 0)
        if cur and cur_len + add_len > max_body:
            chunks.append(f"{header}\n" + "\n".join(cur) + f"\n{footer}")
            cur = [ln]
            cur_len = len(ln)
        else:
            cur.append(ln)
            cur_len += add_len
    if cur:
        chunks.append(f"{header}\n" + "\n".join(cur) + f"\n{footer}")
    return chunks


def _blocks_to_atoms(
    blocks: list[MarkdownBlock], max_chars: int, overlap_chars: int
) -> list[_ChunkAtom]:
    atoms: list[_ChunkAtom] = []
    next_run_id = 1
    for blk in blocks:
        if isinstance(blk, ListBlock):
            run_id = next_run_id
            next_run_id += 1
            rendered_lines = _serialize_list_run(blk.items, renumber=True)
            for item, rendered in zip(blk.items, rendered_lines, strict=True):
                if len(rendered) <= max_chars:
                    atoms.append(
                        _ChunkAtom(
                            text=rendered,
                            list_run_id=run_id,
                            is_code_fence=False,
                            start=item.start,
                            end=item.end,
                        )
                    )
                else:
                    for piece in _split_long_plain_text(
                        rendered, max_chars, overlap_chars
                    ):
                        atoms.append(
                            _ChunkAtom(
                                text=piece,
                                list_run_id=None,
                                is_code_fence=False,
                                start=item.start,
                                end=item.end,
                            )
                        )
            continue

        rendered = _serialize_single_block(blk)
        if isinstance(blk, CodeBlock):
            if len(rendered) <= max_chars:
                atoms.append(
                    _ChunkAtom(
                        text=rendered,
                        list_run_id=None,
                        is_code_fence=True,
                        start=blk.start,
                        end=blk.end,
                    )
                )
            else:
                for piece in _split_oversized_code_block(blk, max_chars):
                    atoms.append(
                        _ChunkAtom(
                            text=piece,
                            list_run_id=None,
                            is_code_fence=True,
                            start=blk.start,
                            end=blk.end,
                        )
                    )
        elif len(rendered) <= max_chars:
            atoms.append(
                _ChunkAtom(
                    text=rendered,
                    list_run_id=None,
                    is_code_fence=False,
                    start=blk.start,
                    end=blk.end,
                )
            )
        else:
            for piece in _split_long_plain_text(rendered, max_chars, overlap_chars):
                atoms.append(
                    _ChunkAtom(
                        text=piece,
                        list_run_id=None,
                        is_code_fence=False,
                        start=blk.start,
                        end=blk.end,
                    )
                )
    return atoms


def _atom_sep(prev: _ChunkAtom, curr: _ChunkAtom) -> str:
    if (
        prev.list_run_id is not None
        and curr.list_run_id is not None
        and prev.list_run_id == curr.list_run_id
    ):
        return "\n"
    return "\n\n"


def _join_atoms(atoms: list[_ChunkAtom]) -> str:
    if not atoms:
        return ""
    parts: list[str] = [atoms[0].text]
    for prev, curr in zip(atoms, atoms[1:]):
        parts.append(_atom_sep(prev, curr) + curr.text)
    return "".join(parts)


def _tail_overlap_atoms(
    atoms: list[_ChunkAtom], overlap_chars: int
) -> list[_ChunkAtom]:
    """Select ~overlap_chars of trailing context without ever splitting a code fence."""
    if not atoms or overlap_chars <= 0:
        return []

    last = atoms[-1]
    if last.is_code_fence:
        if len(last.text) <= overlap_chars:
            return [last]
        return []

    selected: list[_ChunkAtom] = []
    for atom in reversed(atoms):
        if atom.is_code_fence:
            break
        candidate = [atom, *selected]
        cand_len = len(_join_atoms(candidate))
        if cand_len <= overlap_chars + 40:
            selected = candidate
        else:
            break

    if selected:
        return selected

    tail = last.text[-overlap_chars:]
    ws = tail.find(" ")
    if ws != -1 and ws + 1 < len(tail):
        tail = tail[ws + 1 :]
    tail = tail.strip()
    if not tail:
        return []
    overlap_start = max(last.start, last.end - len(tail))
    return [
        _ChunkAtom(
            text=tail,
            list_run_id=last.list_run_id,
            is_code_fence=False,
            start=overlap_start,
            end=last.end,
        )
    ]


def _chunk_section_blocks(
    blocks: list[MarkdownBlock],
    *,
    target_chars: int,
    max_chars: int,
    overlap_chars: int,
) -> list[tuple[str, int, int]]:
    atoms = _blocks_to_atoms(blocks, max_chars=max_chars, overlap_chars=overlap_chars)
    if not atoms:
        return []

    results: list[tuple[str, int, int]] = []
    idx = 0
    n = len(atoms)
    overlap_prefix: list[_ChunkAtom] = []

    while idx < n:
        cur_atoms = [*overlap_prefix, atoms[idx]]
        if len(_join_atoms(cur_atoms)) > max_chars:
            cur_atoms = [atoms[idx]]
        idx += 1

        while idx < n:
            nxt = atoms[idx]
            sep = _atom_sep(cur_atoms[-1], nxt)
            projected_len = len(_join_atoms(cur_atoms)) + len(sep) + len(nxt.text)
            if projected_len <= target_chars:
                cur_atoms.append(nxt)
                idx += 1
            else:
                break

        chunk_text = _join_atoms(cur_atoms)
        char_start = cur_atoms[0].start
        char_end = cur_atoms[-1].end
        results.append((chunk_text, char_start, char_end))

        if idx < n:
            overlap_prefix = _tail_overlap_atoms(cur_atoms, overlap_chars)

    return results


def chunk_markdown(
    content: str,
    *,
    title: str = "",
    target_chars: int = DEFAULT_TARGET_CHARS,
    max_chars: int = DEFAULT_MAX_CHARS,
    overlap_chars: int = DEFAULT_OVERLAP_CHARS,
) -> list[TextChunk]:
    """Split Markdown content into section-aware, block-aligned chunks per CONTRACT §6.1."""
    blocks = parse_markdown(content)
    if not blocks:
        return []

    sections: list[tuple[list[str], list[MarkdownBlock]]] = []
    heading_stack: list[tuple[int, str]] = []
    current_blocks: list[MarkdownBlock] = []
    pending_heading: HeadingBlock | None = None

    for blk in blocks:
        if isinstance(blk, HeadingBlock):
            if current_blocks:
                sections.append(([h for _, h in heading_stack], current_blocks))
                current_blocks = []
                pending_heading = None
            elif pending_heading is not None and blk.level <= pending_heading.level:
                sections.append(([h for _, h in heading_stack], [pending_heading]))
                pending_heading = None

            while heading_stack and heading_stack[-1][0] >= blk.level:
                heading_stack.pop()
            heading_stack.append((blk.level, blk.text))
            pending_heading = blk
        else:
            pending_heading = None
            current_blocks.append(blk)

    if current_blocks:
        sections.append(([h for _, h in heading_stack], current_blocks))
    elif pending_heading is not None:
        sections.append(([h for _, h in heading_stack], [pending_heading]))

    chunks: list[TextChunk] = []
    for heading_path, sec_blocks in sections:
        section_pieces = _chunk_section_blocks(
            sec_blocks,
            target_chars=target_chars,
            max_chars=max_chars,
            overlap_chars=overlap_chars,
        )
        for text, c_start, c_end in section_pieces:
            embed_text = build_embed_text(title, heading_path, text)
            chunks.append(
                TextChunk(
                    chunk_index=len(chunks),
                    heading_path=heading_path,
                    text=text,
                    char_start=c_start,
                    char_end=c_end,
                    embed_text=embed_text,
                    content_hash=compute_content_hash(embed_text),
                )
            )
    return chunks
