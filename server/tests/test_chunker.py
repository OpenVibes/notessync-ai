from __future__ import annotations

from pathlib import Path

from app.services.chunker import (
    build_embed_text,
    chunk_markdown,
    parse_markdown,
    serialize_markdown,
)

LOCAL_FIXTURES_DIR = Path(__file__).resolve().parent / "fixtures" / "markdown"
REPO_FIXTURES_DIR = Path(__file__).resolve().parents[2] / "docs" / "fixtures" / "markdown"


def _fixture_files() -> list[Path]:
    files = sorted(
        p for p in LOCAL_FIXTURES_DIR.glob("*.md") if p.name != "README.md"
    )
    assert len(files) == 4
    return files


def test_markdown_fixtures_roundtrip_byte_for_byte() -> None:
    for local_file in _fixture_files():
        raw = local_file.read_text(encoding="utf-8")
        if REPO_FIXTURES_DIR.exists():
            repo_file = REPO_FIXTURES_DIR / local_file.name
            assert repo_file.exists()
            assert repo_file.read_bytes() == local_file.read_bytes()

        blocks = parse_markdown(raw)
        roundtripped = serialize_markdown(blocks)
        assert roundtripped == raw, f"Roundtrip mismatch on {local_file.name}"


def test_chunk_fixtures_behavior() -> None:
    empty = (LOCAL_FIXTURES_DIR / "02-empty.md").read_text(encoding="utf-8")
    assert chunk_markdown(empty, title="Empty") == []

    blocks_md = (LOCAL_FIXTURES_DIR / "01-blocks.md").read_text(encoding="utf-8")
    chunks = chunk_markdown(blocks_md, title="Design Doc")
    assert len(chunks) == 2
    assert chunks[0].chunk_index == 0
    assert chunks[0].heading_path == ["Heading one"]
    assert "Some paragraph with **bold**" in chunks[0].text
    assert chunks[0].embed_text.startswith("Design Doc > Heading one\n\n")

    assert chunks[1].chunk_index == 1
    assert chunks[1].heading_path == [
        "Heading one",
        "Heading two",
        "Heading three",
    ]
    assert "```python\ndef hello():" in chunks[1].text
    assert "# - [ ] not a to-do, code is never parsed" in chunks[1].text
    assert chunks[1].embed_text.startswith(
        "Design Doc > Heading one > Heading two > Heading three\n\n"
    )

    passthrough = (LOCAL_FIXTURES_DIR / "03-passthrough.md").read_text(encoding="utf-8")
    pt_chunks = chunk_markdown(passthrough, title="Passthrough")
    assert len(pt_chunks) == 1
    assert pt_chunks[0].heading_path == []
    assert "| alpha | 1 |" in pt_chunks[0].text

    mixed = (LOCAL_FIXTURES_DIR / "04-mixed-lists.md").read_text(encoding="utf-8")
    mx_chunks = chunk_markdown(mixed, title="Mixed")
    assert len(mx_chunks) == 1
    assert "1. Numbered\n- Bullet after numbered\n- [ ] To-do after bullet" in mx_chunks[0].text


def test_short_page_is_single_chunk() -> None:
    content = "Short intro paragraph.\n\n- Item A\n- Item B\n"
    chunks = chunk_markdown(content, title="Quick Note")
    assert len(chunks) == 1
    assert chunks[0].heading_path == []
    assert chunks[0].text == "Short intro paragraph.\n\n- Item A\n- Item B"
    assert chunks[0].embed_text == f"Quick Note\n\n{chunks[0].text}"


def test_heading_hierarchy_pop_and_leaf_headings() -> None:
    content = (
        "# Alpha\n\nBody A\n\n"
        "## Beta\n\nBody B\n\n"
        "### Gamma\n\nBody G\n\n"
        "## Delta\n\nBody D\n\n"
        "## Empty Before Sibling\n\n"
        "# Zeta\n\n"
    )
    chunks = chunk_markdown(content, title="Tree")
    assert [c.heading_path for c in chunks] == [
        ["Alpha"],
        ["Alpha", "Beta"],
        ["Alpha", "Beta", "Gamma"],
        ["Alpha", "Delta"],
        ["Alpha", "Empty Before Sibling"],
        ["Zeta"],
    ]
    assert chunks[4].text == "## Empty Before Sibling"
    assert chunks[5].text == "# Zeta"


def test_long_section_splits_at_blocks_with_overlap_and_respects_max() -> None:
    paras = [
        f"Paragraph {i}: " + ("word " * 80).strip() + "."
        for i in range(10)
    ]
    content = "# Long Section\n\n" + "\n\n".join(paras) + "\n"
    chunks = chunk_markdown(content, title="Doc")

    assert len(chunks) >= 3
    for i, c in enumerate(chunks):
        assert c.chunk_index == i
        assert c.heading_path == ["Long Section"]
        assert len(c.text) <= 2000
        assert 0 <= c.char_start <= c.char_end <= len(content)

    # First few chunks target ~1200 chars and overlap ~150 chars with previous chunk
    for prev, curr in zip(chunks, chunks[1:]):
        assert len(prev.text) <= 1300
        tail = prev.text[-100:].strip()
        assert tail[:40] in curr.text


def test_code_fence_never_split_when_under_max_chars() -> None:
    intro = "Intro text. " + ("abc " * 200).strip()
    code_body = "\n".join(
        f"def fn_{i}():\n    # # Not a heading\n    return {i}" for i in range(28)
    )
    code_fence = f"```python\n{code_body}\n```"
    assert 1200 < len(code_fence) <= 2000
    outro = "Conclusion. " + ("xyz " * 200).strip()

    content = f"# Code Note\n\n{intro}\n\n{code_fence}\n\n{outro}\n"
    chunks = chunk_markdown(content, title="Code")

    code_chunks = [c for c in chunks if "def fn_0():" in c.text]
    assert len(code_chunks) == 1
    assert code_fence in code_chunks[0].text
    assert len(code_chunks[0].text) <= 2000
    # Fake "# Not a heading" inside code block must not alter heading_path
    assert all(c.heading_path == ["Code Note"] for c in chunks)


def test_oversized_paragraph_and_code_fence_respect_hard_max_2000() -> None:
    huge_para = ("sentence number one with plenty of words. " * 120).strip()
    assert len(huge_para) > 4000

    huge_code_lines = "\n".join(f"print('line number {i:04d} with extra padding text')" for i in range(100))
    huge_code = f"```python\n{huge_code_lines}\n```"
    assert len(huge_code) > 4000

    chunks = chunk_markdown(f"{huge_para}\n\n{huge_code}\n", title="Huge")
    assert len(chunks) >= 4
    for c in chunks:
        assert len(c.text) <= 2000
        # Every code chunk has balanced ``` fences
        fence_count = c.text.count("```")
        assert fence_count % 2 == 0


def test_embed_text_and_content_hash_sensitivity() -> None:
    assert build_embed_text("Title", ["A", "B"], "Body") == "Title > A > B\n\nBody"
    assert build_embed_text("Title", [], "Body") == "Title\n\nBody"
    assert build_embed_text("", ["A"], "Body") == "A\n\nBody"
    assert build_embed_text("Title", [], "") == "Title"

    c1 = chunk_markdown("# Sec\n\nHello world\n", title="Title A")
    c2 = chunk_markdown("# Sec\n\nHello world\n", title="Title B")
    assert c1[0].content_hash != c2[0].content_hash
