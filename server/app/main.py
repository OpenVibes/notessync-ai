from __future__ import annotations

import logging
import time
import uuid
from collections.abc import AsyncIterator
from contextlib import AsyncExitStack, asynccontextmanager

from fastapi import FastAPI
from fastapi.middleware.cors import CORSMiddleware
from starlette.routing import Route
from starlette.types import ASGIApp, Message, Receive, Scope, Send

from app.config import Settings, get_settings
from app.db import create_engine, create_session_factory
from app.errors import error_response, register_exception_handlers
from app.logging import configure_logging
from app.mcp_server import create_mcp_bundle
from app.routers import auth, health, pages, search_ai, sync
from app.services.indexer import IndexWorker, verify_embedding_dimension
from app.services.ollama import OllamaClient

access_logger = logging.getLogger("notessync.access")


class RequestSizeAndLoggingMiddleware:
    """ASGI middleware enforcing max payload size and emitting structured access logs."""

    def __init__(self, app: ASGIApp, *, max_body_bytes: int) -> None:
        self.app = app
        self.max_body_bytes = max_body_bytes

    async def __call__(self, scope: Scope, receive: Receive, send: Send) -> None:
        if scope["type"] != "http":
            await self.app(scope, receive, send)
            return

        start = time.monotonic()
        request_id = str(uuid.uuid4())
        method = scope.get("method", "")
        path = scope.get("path", "")

        headers = dict(scope.get("headers") or [])
        content_length_raw = headers.get(b"content-length")
        if content_length_raw is not None:
            try:
                content_length = int(content_length_raw.decode("ascii"))
            except ValueError:
                resp = error_response(400, "invalid_request", "Invalid Content-Length header.")
                await resp(scope, receive, send)
                return
            if content_length > self.max_body_bytes:
                resp = error_response(
                    413,
                    "payload_too_large",
                    "Request payload exceeds maximum allowed size.",
                )
                await resp(scope, receive, send)
                return

        bytes_received = 0

        async def limited_receive() -> Message:
            nonlocal bytes_received
            message = await receive()
            if message["type"] == "http.request":
                bytes_received += len(message.get("body", b""))
                if bytes_received > self.max_body_bytes:
                    raise _PayloadTooLargeError()
            return message

        status_code = 500

        async def tracked_send(message: Message) -> None:
            nonlocal status_code
            if message["type"] == "http.response.start":
                status_code = int(message["status"])
            await send(message)

        try:
            await self.app(scope, limited_receive, tracked_send)
        except _PayloadTooLargeError:
            status_code = 413
            resp = error_response(
                413,
                "payload_too_large",
                "Request payload exceeds maximum allowed size.",
            )
            await resp(scope, receive, send)
        finally:
            duration_ms = round((time.monotonic() - start) * 1000.0, 2)
            state = scope.get("state")
            user_id = getattr(state, "user_id", None) if state is not None else None
            if isinstance(state, dict):
                user_id = state.get("user_id")
            access_logger.info(
                "%s %s -> %s",
                method,
                path,
                status_code,
                extra={
                    "request_id": request_id,
                    "method": method,
                    "path": path,
                    "status_code": status_code,
                    "duration_ms": duration_ms,
                    **({"user_id": user_id} if user_id else {}),
                },
            )


class _PayloadTooLargeError(Exception):
    pass


def create_app(settings: Settings | None = None) -> FastAPI:
    cfg = settings or get_settings()
    configure_logging(cfg.log_level)

    mcp_server = None

    @asynccontextmanager
    async def lifespan(application: FastAPI) -> AsyncIterator[None]:
        application.state.settings = cfg
        owns_engine = getattr(application.state, "db_engine", None) is None
        if owns_engine:
            engine = create_engine(cfg.database_url)
            application.state.db_engine = engine
            application.state.session_factory = create_session_factory(engine)
        else:
            engine = application.state.db_engine

        owns_ollama = getattr(application.state, "ollama_client", None) is None
        if owns_ollama:
            ollama_client = OllamaClient(
                base_url=cfg.ollama_url,
                embed_model=cfg.embed_model,
                llm_model=cfg.llm_model,
                embed_dim=cfg.embed_dim,
                llm_num_ctx=cfg.llm_num_ctx,
                embed_timeout=cfg.ollama_embed_timeout_seconds,
                llm_timeout=cfg.ollama_llm_timeout_seconds,
                cache_size=cfg.embed_cache_size,
            )
            application.state.ollama_client = ollama_client
        else:
            ollama_client = application.state.ollama_client

        if not getattr(application.state, "semantic_checked", False):
            application.state.semantic_enabled = await verify_embedding_dimension(
                ollama_client, expected_dim=cfg.embed_dim
            )
            application.state.semantic_checked = True

        def _is_semantic() -> bool:
            return bool(getattr(application.state, "semantic_enabled", True))

        def _disable_semantic() -> None:
            application.state.semantic_enabled = False

        worker: IndexWorker | None = None
        if not getattr(application.state, "disable_background_worker", False):
            worker = IndexWorker(
                engine=engine,
                session_factory=application.state.session_factory,
                ollama=ollama_client,
                settings=cfg,
                is_semantic_enabled=_is_semantic,
                disable_semantic=_disable_semantic,
            )
            application.state.index_worker = worker
            worker.start()

        async with AsyncExitStack() as stack:
            if mcp_server is not None:
                await stack.enter_async_context(mcp_server.session_manager.run())
            try:
                yield
            finally:
                if worker is not None:
                    await worker.stop()
                if owns_ollama:
                    await ollama_client.aclose()
                if owns_engine:
                    await application.state.db_engine.dispose()

    application = FastAPI(
        title="NotesSync AI Server",
        version=cfg.app_version,
        lifespan=lifespan,
    )
    application.state.settings = cfg
    application.state.semantic_enabled = True
    application.state.semantic_checked = False

    application.add_middleware(
        RequestSizeAndLoggingMiddleware,
        max_body_bytes=cfg.max_request_body_bytes,
    )
    application.add_middleware(
        CORSMiddleware,
        allow_origins=["*"],
        allow_methods=["*"],
        allow_headers=["*"],
        allow_credentials=False,
    )

    register_exception_handlers(application)

    application.include_router(health.router)
    application.include_router(auth.router)
    application.include_router(sync.router)
    application.include_router(pages.router)
    application.include_router(search_ai.router)

    mcp_server, mcp_asgi = create_mcp_bundle(application)
    application.state.mcp_server = mcp_server
    for mcp_path in ("/mcp", "/mcp/"):
        application.router.routes.append(
            Route(
                mcp_path,
                endpoint=mcp_asgi,
                methods=["GET", "POST", "DELETE"],
                include_in_schema=False,
            )
        )

    return application


app = create_app()
