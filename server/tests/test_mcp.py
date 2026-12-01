from __future__ import annotations

import re
import uuid
from collections.abc import Callable
from datetime import datetime, timedelta, timezone

import httpx
import jwt
from httpx import ASGITransport, AsyncClient
from mcp import ClientSession
from mcp.client.streamable_http import streamable_http_client
from sqlalchemy import select, update
from sqlalchemy.ext.asyncio import AsyncEngine, AsyncSession, async_sessionmaker

from app.config import Settings
from app.main import create_app
from app.models import IndexQueue, PageRevision
from tests.test_indexer_search_ai import FakeOllamaServer


def _extract_text(result: object) -> str:
    content = getattr(result, "content", [])
    return "\n".join(getattr(part, "text", "") for part in content)


def _extract_uuid(text_val: str) -> str:
    m = re.search(
        r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}",
        text_val,
    )
    assert m is not None, f"Expected UUID in: {text_val!r}"
    return m.group(0)


async def test_mcp_auth_and_end_to_end_lifecycle(
    db_engine: AsyncEngine,
    session_factory: async_sessionmaker[AsyncSession],
    db_session: AsyncSession,
    make_settings: Callable[..., Settings],
) -> None:
    cfg = make_settings(index_debounce_seconds=0.0, index_poll_interval_seconds=0.05)
    fake_ollama = FakeOllamaServer()
    ollama_client = fake_ollama.make_client(cfg)
    app = create_app(cfg)
    app.state.db_engine = db_engine
    app.state.session_factory = session_factory
    app.state.ollama_client = ollama_client

    try:
        async with app.router.lifespan_context(app):
            transport = ASGITransport(app=app)
            async with AsyncClient(
                transport=transport, base_url="http://testserver"
            ) as rest_client:
                reg_a = await rest_client.post(
                    "/api/v1/auth/register",
                    json={"username": "alice", "password": "password123", "device_name": "Mac"},
                )
                assert reg_a.status_code == 201
                jwt_a = reg_a.json()["access_token"]
                uid_a = reg_a.json()["user"]["id"]

                tok_a_resp = await rest_client.post(
                    "/api/v1/tokens",
                    json={"name": "Claude Code"},
                    headers={"Authorization": f"Bearer {jwt_a}"},
                )
                assert tok_a_resp.status_code == 201
                nsk_a = tok_a_resp.json()["token"]

                reg_b = await rest_client.post(
                    "/api/v1/auth/register",
                    json={"username": "bob", "password": "password123", "device_name": "Mac"},
                )
                jwt_b = reg_b.json()["access_token"]
                tok_b_resp = await rest_client.post(
                    "/api/v1/tokens",
                    json={"name": "Bob Agent"},
                    headers={"Authorization": f"Bearer {jwt_b}"},
                )
                nsk_b = tok_b_resp.json()["token"]

                # 1. Auth failures rejected with 401 BEFORE MCP layer
                unauth_resp = await rest_client.post(
                    "/mcp",
                    json={"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {}},
                )
                assert unauth_resp.status_code == 401
                assert unauth_resp.json()["error"]["code"] == "unauthorized"

                bad_nsk_resp = await rest_client.post(
                    "/mcp",
                    json={"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {}},
                    headers={"Authorization": "Bearer nsk_invalid_token_value"},
                )
                assert bad_nsk_resp.status_code == 401
                assert bad_nsk_resp.json()["error"]["code"] == "unauthorized"

                now_ts = int(datetime.now(timezone.utc).timestamp())
                expired_jwt = jwt.encode(
                    {"sub": uid_a, "iat": now_ts - 7200, "exp": now_ts - 5, "jti": str(uuid.uuid4())},
                    cfg.jwt_secret,
                    algorithm="HS256",
                )
                exp_resp = await rest_client.post(
                    "/mcp",
                    json={"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {}},
                    headers={"Authorization": f"Bearer {expired_jwt}"},
                )
                assert exp_resp.status_code == 401
                assert exp_resp.json()["error"]["code"] == "token_expired"

            # 2. Access JWT also accepted at /mcp
            async with httpx.AsyncClient(
                transport=ASGITransport(app=app),
                base_url="http://testserver",
                headers={"Authorization": f"Bearer {jwt_a}"},
            ) as jwt_http:
                async with streamable_http_client(
                    "http://testserver/mcp", http_client=jwt_http
                ) as (r_s, w_s, _):
                    async with ClientSession(r_s, w_s) as sess_jwt:
                        init_jwt = await sess_jwt.initialize()
                        assert init_jwt.serverInfo.name == "NotesSync AI"

            # 3. Full E2E flow with personal API token (nsk_...)
            async with httpx.AsyncClient(
                transport=ASGITransport(app=app),
                base_url="http://testserver",
                headers={"Authorization": f"Bearer {nsk_a}"},
            ) as mcp_http:
                async with streamable_http_client(
                    "http://testserver/mcp", http_client=mcp_http
                ) as (read_stream, write_stream, _):
                    async with ClientSession(read_stream, write_stream) as session:
                        init_res = await session.initialize()
                        assert init_res.instructions is not None
                        assert "search_notes" in init_res.instructions
                        assert "read_page" in init_res.instructions
                        assert "edit_page" in init_res.instructions
                        assert "- [ ]" in init_res.instructions

                        tools_res = await session.list_tools()
                        tool_names = {t.name for t in tools_res.tools}
                        expected_tools = {
                            "list_pages",
                            "get_page_tree",
                            "search_notes",
                            "read_page",
                            "create_page",
                            "update_page",
                            "edit_page",
                            "append_to_page",
                            "move_page",
                            "delete_page",
                            "restore_page",
                            "list_recent",
                            "find_related",
                            "ask_notes",
                        }
                        assert tool_names == expected_tools

                        # Create root page + child page + sibling page
                        c_root = await session.call_tool(
                            "create_page",
                            arguments={
                                "title": "Deploy Guide",
                                "icon": "🚀",
                                "content": "# Overview\n\nDeploy kubernetes containers.\nItem alpha.\nItem alpha.\n\n## Tasks\n\n- [ ] Build image\n",
                            },
                        )
                        assert not c_root.isError
                        root_id = _extract_uuid(_extract_text(c_root))

                        c_child = await session.call_tool(
                            "create_page",
                            arguments={
                                "title": "Child Runbook",
                                "parent_id": root_id,
                                "content": "# Steps\n\nRun docker compose up.\n",
                            },
                        )
                        assert not c_child.isError
                        child_id = _extract_uuid(_extract_text(c_child))

                        c_sib = await session.call_tool(
                            "create_page",
                            arguments={
                                "title": "Kubernetes Reference",
                                "content": "# Reference\n\nDocker and kubernetes cluster notes.\n",
                            },
                        )
                        assert not c_sib.isError
                        sib_id = _extract_uuid(_extract_text(c_sib))

                        # list_pages, get_page_tree, list_recent
                        lp_res = await session.call_tool("list_pages", arguments={})
                        assert "Deploy Guide" in _extract_text(lp_res)
                        tree_res = await session.call_tool("get_page_tree", arguments={})
                        tree_txt = _extract_text(tree_res)
                        assert "Deploy Guide" in tree_txt and "Child Runbook" in tree_txt
                        rec_res = await session.call_tool("list_recent", arguments={"limit": 5})
                        assert "Kubernetes Reference" in _extract_text(rec_res)

                        # read_page with line numbers
                        rp = await session.call_tool(
                            "read_page",
                            arguments={"page_id": root_id, "with_line_numbers": True},
                        )
                        rp_txt = _extract_text(rp)
                        assert "rev: 1" in rp_txt
                        assert "Child Runbook" in rp_txt
                        assert "1: # Overview" in rp_txt

                        # edit_page atomic failure cases (no changes applied!)
                        err_not_found = await session.call_tool(
                            "edit_page",
                            arguments={
                                "page_id": root_id,
                                "edits": [
                                    {"old_text": "Deploy kubernetes", "new_text": "Deploy k8s"},
                                    {"old_text": "missing phrase", "new_text": "nope"},
                                ],
                            },
                        )
                        assert err_not_found.isError
                        assert "not found" in _extract_text(err_not_found).lower()

                        err_ambig = await session.call_tool(
                            "edit_page",
                            arguments={
                                "page_id": root_id,
                                "edits": [{"old_text": "Item alpha.", "new_text": "Item beta."}],
                            },
                        )
                        assert err_ambig.isError
                        assert "2 times" in _extract_text(err_ambig)

                        err_rev = await session.call_tool(
                            "edit_page",
                            arguments={
                                "page_id": root_id,
                                "expected_rev": 99,
                                "edits": [{"old_text": "Deploy kubernetes", "new_text": "Deploy k8s"}],
                            },
                        )
                        assert err_rev.isError
                        assert "1" in _extract_text(err_rev)

                        # Confirm page still at rev 1 and unchanged
                        rp_check = await session.call_tool("read_page", arguments={"page_id": root_id})
                        assert "rev: 1" in _extract_text(rp_check)
                        assert "Deploy kubernetes containers." in _extract_text(rp_check)

                        # Valid edit_page -> rev becomes 2
                        ok_edit = await session.call_tool(
                            "edit_page",
                            arguments={
                                "page_id": root_id,
                                "expected_rev": 1,
                                "edits": [
                                    {
                                        "old_text": "Deploy kubernetes containers.",
                                        "new_text": "Deploy kubernetes production containers.",
                                    }
                                ],
                            },
                        )
                        assert not ok_edit.isError
                        assert "rev: 2" in _extract_text(ok_edit)

                        # append_to_page under_heading
                        app_res = await session.call_tool(
                            "append_to_page",
                            arguments={
                                "page_id": root_id,
                                "under_heading": "Tasks",
                                "content": "- [ ] Verify healthcheck",
                            },
                        )
                        assert not app_res.isError
                        assert "rev: 3" in _extract_text(app_res)

                        # update_page expected_rev mismatch + valid update
                        upd_bad = await session.call_tool(
                            "update_page",
                            arguments={
                                "page_id": root_id,
                                "title": "Stale",
                                "expected_rev": 2,
                            },
                        )
                        assert upd_bad.isError
                        assert "3" in _extract_text(upd_bad)

                        upd_ok = await session.call_tool(
                            "update_page",
                            arguments={
                                "page_id": root_id,
                                "is_favorite": True,
                                "expected_rev": 3,
                            },
                        )
                        assert not upd_ok.isError
                        assert "rev: 4" in _extract_text(upd_ok)

                        # Index pages via worker and run search_notes, find_related, ask_notes
                        await db_session.execute(
                            update(IndexQueue).values(
                                enqueued_at=datetime.now(timezone.utc) - timedelta(seconds=5)
                            )
                        )
                        await db_session.commit()
                        worker = app.state.index_worker
                        await worker.process_once()

                        s_res = await session.call_tool(
                            "search_notes",
                            arguments={"query": "production containers", "mode": "hybrid"},
                        )
                        assert not s_res.isError
                        assert root_id in _extract_text(s_res)

                        rel_res = await session.call_tool(
                            "find_related", arguments={"page_id": root_id, "limit": 3}
                        )
                        assert not rel_res.isError
                        assert sib_id in _extract_text(rel_res)

                        fake_ollama.next_chat_answer = "Production containers use kubernetes [1]."
                        ask_res = await session.call_tool(
                            "ask_notes",
                            arguments={"question": "What runs in production?", "page_id": root_id},
                        )
                        assert not ask_res.isError
                        assert "kubernetes" in _extract_text(ask_res).lower()

                        # move_page: move child_id to top level after root_id
                        mv_res = await session.call_tool(
                            "move_page",
                            arguments={
                                "page_id": child_id,
                                "new_parent_id": None,
                                "after_page_id": root_id,
                            },
                        )
                        assert not mv_res.isError
                        assert "parent_id: `root`" in _extract_text(mv_res)

                        # Cycle move rejected
                        mv_cycle = await session.call_tool(
                            "move_page",
                            arguments={"page_id": root_id, "new_parent_id": root_id},
                        )
                        assert mv_cycle.isError

                        # delete_page (soft) -> restore_page -> delete_page(permanent=True)
                        del_soft = await session.call_tool(
                            "delete_page",
                            arguments={"page_id": child_id, "permanent": False},
                        )
                        assert not del_soft.isError
                        assert "Moved to Trash" in _extract_text(del_soft)

                        rest_res = await session.call_tool(
                            "restore_page", arguments={"page_id": child_id}
                        )
                        assert not rest_res.isError
                        assert "Restored" in _extract_text(rest_res)

                        del_perm = await session.call_tool(
                            "delete_page",
                            arguments={"page_id": child_id, "permanent": True},
                        )
                        assert not del_perm.isError
                        assert "purged: true" in _extract_text(del_perm)

                        # Verify revisions all recorded source='mcp' and sync pull sees them
                        revs = list(
                            (
                                await db_session.scalars(
                                    select(PageRevision)
                                    .where(PageRevision.page_id == uuid.UUID(root_id))
                                    .order_by(PageRevision.rev.asc())
                                )
                            ).all()
                        )
                        assert len(revs) == 4
                        assert all(r.source == "mcp" for r in revs)

            # 4. Bob cannot read Alice's page via MCP
            async with httpx.AsyncClient(
                transport=ASGITransport(app=app),
                base_url="http://testserver",
                headers={"Authorization": f"Bearer {nsk_b}"},
            ) as bob_http:
                async with streamable_http_client(
                    "http://testserver/mcp", http_client=bob_http
                ) as (br, bw, _):
                    async with ClientSession(br, bw) as bob_session:
                        await bob_session.initialize()
                        bob_read = await bob_session.call_tool(
                            "read_page", arguments={"page_id": root_id}
                        )
                        assert bob_read.isError
    finally:
        await ollama_client.aclose()
