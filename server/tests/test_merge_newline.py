from app.services.merge import canonical_content, three_way_merge_content


def test_canonical_content_has_one_final_newline():
    assert canonical_content("") == ""
    assert canonical_content("  \n\n") == ""
    assert canonical_content("a") == "a\n"
    assert canonical_content("a\n\n\n") == "a\n"
    assert canonical_content("a\r\nb") == "a\nb\n"


def test_missing_final_newline_does_not_conflict():
    base = "# Shopping\n\n- [ ] milk\n- [ ] bread\n\nLast line."
    server = base + "\n\nAppended by MCP."
    client = "# Shopping\n\n- [ ] milk\n- [x] bread\n\nLast line.\n"
    merged, conflict = three_way_merge_content(base, server, client)
    assert not conflict
    assert merged == "# Shopping\n\n- [ ] milk\n- [x] bread\n\nLast line.\n\nAppended by MCP.\n"


def test_same_line_edits_still_conflict():
    base = "a\nb\nc\n"
    merged, conflict = three_way_merge_content(base, "a\nB1\nc\n", "a\nB2\nc\n")
    assert conflict
    assert merged == "a\nB1\nc\n"
