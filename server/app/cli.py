from __future__ import annotations

import argparse
import asyncio
import getpass
import sys
import uuid

from sqlalchemy import select, text
from sqlalchemy.exc import IntegrityError

from app.config import get_settings
from app.db import create_engine, create_session_factory
from app.models import User
from app.schemas import normalize_username, now_utc_ms
from app.services.auth import create_api_token, hash_password


async def _cmd_create_user(username_raw: str, password_stdin: bool) -> int:
    try:
        username = normalize_username(username_raw)
    except ValueError as exc:
        print(f"Error: {exc}", file=sys.stderr)
        return 1

    if password_stdin:
        password = sys.stdin.read().rstrip("\r\n")
    else:
        password = getpass.getpass("Password: ")
        confirm = getpass.getpass("Confirm password: ")
        if password != confirm:
            print("Error: passwords do not match.", file=sys.stderr)
            return 1

    if not (8 <= len(password) <= 256):
        print("Error: password must be between 8 and 256 characters.", file=sys.stderr)
        return 1

    settings = get_settings()
    engine = create_engine(settings.database_url)
    session_factory = create_session_factory(engine)
    try:
        async with session_factory() as session:
            async with session.begin():
                existing = await session.scalar(
                    select(User.id).where(User.username == username)
                )
                if existing is not None:
                    print(f"Error: user '{username}' already exists.", file=sys.stderr)
                    return 1
                user = User(
                    id=uuid.uuid4(),
                    username=username,
                    password_hash=hash_password(password),
                    created_at=now_utc_ms(),
                )
                session.add(user)
                try:
                    await session.flush()
                except IntegrityError:
                    print(f"Error: user '{username}' already exists.", file=sys.stderr)
                    return 1
        print(f"Created user '{username}' (id={user.id}).")
        return 0
    finally:
        await engine.dispose()


async def _cmd_create_token(username_raw: str, name_raw: str) -> int:
    try:
        username = normalize_username(username_raw)
    except ValueError as exc:
        print(f"Error: {exc}", file=sys.stderr)
        return 1

    name = name_raw.strip()
    if not (1 <= len(name) <= 100):
        print("Error: token name must be 1-100 characters.", file=sys.stderr)
        return 1

    settings = get_settings()
    engine = create_engine(settings.database_url)
    session_factory = create_session_factory(engine)
    try:
        async with session_factory() as session:
            user = await session.scalar(select(User).where(User.username == username))
        if user is None:
            print(f"Error: user '{username}' not found.", file=sys.stderr)
            return 1

        async with session_factory() as session:
            created = await create_api_token(session, user_id=user.id, name=name)

        print(f"Created token '{created.name}' (id={created.id}) for '{username}'.")
        print(f"Token (shown once): {created.token}")
        return 0
    finally:
        await engine.dispose()


async def _cmd_reindex(all_pages: bool) -> int:
    settings = get_settings()
    engine = create_engine(settings.database_url)
    session_factory = create_session_factory(engine)
    now = now_utc_ms()
    try:
        async with session_factory() as session:
            async with session.begin():
                if all_pages:
                    sql = text(
                        """
                        INSERT INTO index_queue (page_id, user_id, enqueued_at)
                        SELECT id, user_id, :now
                        FROM pages
                        WHERE purged IS FALSE
                        ON CONFLICT (page_id) DO UPDATE
                        SET user_id = EXCLUDED.user_id,
                            enqueued_at = EXCLUDED.enqueued_at
                        """
                    )
                else:
                    sql = text(
                        """
                        INSERT INTO index_queue (page_id, user_id, enqueued_at)
                        SELECT p.id, p.user_id, :now
                        FROM pages p
                        WHERE p.purged IS FALSE
                          AND NOT EXISTS (
                              SELECT 1 FROM page_chunks c WHERE c.page_id = p.id
                          )
                        ON CONFLICT (page_id) DO UPDATE
                        SET user_id = EXCLUDED.user_id,
                            enqueued_at = EXCLUDED.enqueued_at
                        """
                    )
                result = await session.execute(sql, {"now": now})
                count = result.rowcount or 0
        print(f"Enqueued {count} page(s) for indexing.")
        return 0
    finally:
        await engine.dispose()


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="python -m app.cli",
        description="NotesSync AI server administration CLI",
    )
    sub = parser.add_subparsers(dest="command", required=True)

    cu = sub.add_parser("create-user", help="Create a new user account")
    cu.add_argument("username", help="Username (3-32 chars, [a-z0-9_.-])")
    cu.add_argument(
        "--password-stdin",
        action="store_true",
        help="Read password from stdin instead of interactive prompt",
    )

    ct = sub.add_parser("create-token", help="Create a personal API token (nsk_...)")
    ct.add_argument("username", help="Owner username")
    ct.add_argument("name", help="Human-readable token name")

    rx = sub.add_parser("reindex", help="Enqueue pages for background indexing")
    rx.add_argument(
        "--all",
        action="store_true",
        help="Enqueue all non-purged pages, even if already indexed",
    )

    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)

    if args.command == "create-user":
        return asyncio.run(_cmd_create_user(args.username, args.password_stdin))
    if args.command == "create-token":
        return asyncio.run(_cmd_create_token(args.username, args.name))
    if args.command == "reindex":
        return asyncio.run(_cmd_reindex(args.all))
    parser.print_help()
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
