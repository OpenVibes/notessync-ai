from __future__ import annotations

import asyncio
import json
import logging
from collections import OrderedDict
from collections.abc import AsyncIterator
from contextlib import asynccontextmanager
from typing import Any

import httpx

logger = logging.getLogger("notessync.ollama")


class OllamaUnavailableError(Exception):
    """Raised when Ollama is unreachable, times out, or cannot serve a request."""


class OllamaModelError(OllamaUnavailableError):
    """Raised when Ollama rejects a model request (e.g. model not found)."""


class OllamaDimensionMismatchError(OllamaUnavailableError):
    """Raised when the configured embedding model returns an unexpected vector size."""

    def __init__(self, model: str, actual_dim: int, expected_dim: int) -> None:
        super().__init__(
            f"Embedding model '{model}' returned dimension {actual_dim}, expected {expected_dim}."
        )
        self.model = model
        self.actual_dim = actual_dim
        self.expected_dim = expected_dim


def model_in_tags(available_models: list[str], target_model: str) -> bool:
    """Match Ollama tag names including implicit ':latest'."""
    if target_model in available_models:
        return True
    if ":" not in target_model and f"{target_model}:latest" in available_models:
        return True
    return False


class OllamaClient:
    """Async client for Ollama /api/tags, /api/embed, and /api/chat with LRU query cache."""

    def __init__(
        self,
        *,
        base_url: str,
        embed_model: str,
        llm_model: str,
        embed_dim: int = 1024,
        llm_num_ctx: int = 16384,
        embed_timeout: float = 30.0,
        llm_timeout: float = 120.0,
        cache_size: int = 512,
        http_client: httpx.AsyncClient | None = None,
    ) -> None:
        self.base_url = base_url.rstrip("/")
        self.embed_model = embed_model
        self.llm_model = llm_model
        self.embed_dim = embed_dim
        self.llm_num_ctx = llm_num_ctx
        self.embed_timeout = embed_timeout
        self.llm_timeout = llm_timeout
        self._cache_size = max(1, cache_size)
        self._embed_cache: OrderedDict[tuple[str, str], list[float]] = OrderedDict()
        self._owns_client = http_client is None
        self._client = http_client or httpx.AsyncClient(base_url=self.base_url)

    async def aclose(self) -> None:
        if self._owns_client:
            await self._client.aclose()

    def clear_cache(self) -> None:
        self._embed_cache.clear()

    def _cache_get(self, key: tuple[str, str]) -> list[float] | None:
        val = self._embed_cache.get(key)
        if val is not None:
            self._embed_cache.move_to_end(key)
        return val

    def _cache_set(self, key: tuple[str, str], value: list[float]) -> None:
        self._embed_cache[key] = value
        self._embed_cache.move_to_end(key)
        while len(self._embed_cache) > self._cache_size:
            self._embed_cache.popitem(last=False)

    async def list_models(self) -> list[str]:
        try:
            resp = await self._client.get(
                f"{self.base_url}/api/tags", timeout=2.0
            )
            resp.raise_for_status()
            data = resp.json()
        except (httpx.HTTPError, ValueError) as exc:
            raise OllamaUnavailableError(f"Ollama tags check failed: {exc}") from exc

        models = data.get("models")
        if not isinstance(models, list):
            return []
        names: list[str] = []
        for entry in models:
            if isinstance(entry, dict) and isinstance(entry.get("name"), str):
                names.append(entry["name"])
        return names

    async def embed(
        self,
        texts: list[str],
        *,
        model: str | None = None,
        max_attempts: int = 3,
        batch_size: int = 32,
    ) -> list[list[float]]:
        if not texts:
            return []
        target_model = model or self.embed_model
        all_vectors: list[list[float]] = []

        for offset in range(0, len(texts), batch_size):
            batch = texts[offset : offset + batch_size]
            vectors = await self._embed_batch(
                batch, model=target_model, max_attempts=max_attempts
            )
            all_vectors.extend(vectors)
        return all_vectors

    async def _embed_batch(
        self,
        batch: list[str],
        *,
        model: str,
        max_attempts: int,
    ) -> list[list[float]]:
        last_exc: Exception | None = None
        for attempt in range(max(1, max_attempts)):
            try:
                resp = await self._client.post(
                    f"{self.base_url}/api/embed",
                    json={"model": model, "input": batch},
                    timeout=self.embed_timeout,
                )
            except (httpx.ConnectError, httpx.TimeoutException, httpx.TransportError) as exc:
                last_exc = exc
                if attempt + 1 < max_attempts:
                    await asyncio.sleep(min(2.0, 0.25 * (2**attempt)))
                    continue
                raise OllamaUnavailableError(
                    f"Ollama embed request failed: {exc}"
                ) from exc

            if resp.status_code in (400, 404):
                detail = resp.text[:300]
                raise OllamaModelError(
                    f"Ollama embed error ({resp.status_code}): {detail}"
                )
            if resp.status_code >= 500:
                last_exc = OllamaUnavailableError(
                    f"Ollama embed returned HTTP {resp.status_code}"
                )
                if attempt + 1 < max_attempts:
                    await asyncio.sleep(min(2.0, 0.25 * (2**attempt)))
                    continue
                raise last_exc
            if resp.status_code >= 400:
                raise OllamaUnavailableError(
                    f"Ollama embed returned HTTP {resp.status_code}: {resp.text[:200]}"
                )

            try:
                payload = resp.json()
            except ValueError as exc:
                raise OllamaUnavailableError(
                    f"Invalid JSON from Ollama embed: {exc}"
                ) from exc

            embeddings = payload.get("embeddings")
            if not isinstance(embeddings, list) or len(embeddings) != len(batch):
                raise OllamaUnavailableError(
                    "Ollama embed returned unexpected embeddings payload."
                )

            parsed: list[list[float]] = []
            for vec in embeddings:
                if not isinstance(vec, list) or not vec:
                    raise OllamaUnavailableError("Ollama embed returned empty vector.")
                if len(vec) != self.embed_dim:
                    raise OllamaDimensionMismatchError(
                        model=model,
                        actual_dim=len(vec),
                        expected_dim=self.embed_dim,
                    )
                parsed.append([float(x) for x in vec])
            return parsed

        raise OllamaUnavailableError(f"Ollama embed failed: {last_exc}")

    async def embed_query(
        self, query: str, *, model: str | None = None
    ) -> list[float]:
        target_model = model or self.embed_model
        key = (target_model, query)
        cached = self._cache_get(key)
        if cached is not None:
            return cached

        vectors = await self.embed([query], model=target_model, max_attempts=2)
        vec = vectors[0]
        self._cache_set(key, vec)
        return vec

    async def chat(
        self,
        messages: list[dict[str, str]],
        *,
        model: str | None = None,
        temperature: float = 0.1,
        num_ctx: int | None = None,
    ) -> str:
        target_model = model or self.llm_model
        payload: dict[str, Any] = {
            "model": target_model,
            "messages": messages,
            "stream": False,
            "options": {
                "temperature": temperature,
                "num_ctx": num_ctx or self.llm_num_ctx,
            },
        }
        # Disable hidden reasoning trace for thinking-capable models like qwen3
        if "qwen3" in target_model.lower():
            payload["think"] = False

        try:
            resp = await self._client.post(
                f"{self.base_url}/api/chat",
                json=payload,
                timeout=self.llm_timeout,
            )
        except (httpx.ConnectError, httpx.TimeoutException, httpx.TransportError) as exc:
            raise OllamaUnavailableError(f"Ollama chat failed: {exc}") from exc

        if resp.status_code >= 400:
            raise OllamaUnavailableError(
                f"Ollama chat error ({resp.status_code}): {resp.text[:300]}"
            )

        try:
            data = resp.json()
        except ValueError as exc:
            raise OllamaUnavailableError(f"Invalid JSON from Ollama chat: {exc}") from exc

        message = data.get("message")
        if not isinstance(message, dict) or not isinstance(message.get("content"), str):
            raise OllamaUnavailableError("Ollama chat returned missing message content.")
        return message["content"]

    @asynccontextmanager
    async def open_chat_stream(
        self,
        messages: list[dict[str, str]],
        *,
        model: str | None = None,
        temperature: float = 0.1,
        num_ctx: int | None = None,
    ) -> AsyncIterator[AsyncIterator[str]]:
        target_model = model or self.llm_model
        payload: dict[str, Any] = {
            "model": target_model,
            "messages": messages,
            "stream": True,
            "options": {
                "temperature": temperature,
                "num_ctx": num_ctx or self.llm_num_ctx,
            },
        }
        if "qwen3" in target_model.lower():
            payload["think"] = False

        try:
            stream_cm = self._client.stream(
                "POST",
                f"{self.base_url}/api/chat",
                json=payload,
                timeout=self.llm_timeout,
            )
            resp = await stream_cm.__aenter__()
        except (httpx.ConnectError, httpx.TimeoutException, httpx.TransportError) as exc:
            raise OllamaUnavailableError(f"Ollama stream chat failed: {exc}") from exc

        try:
            if resp.status_code >= 400:
                body = (await resp.aread()).decode("utf-8", errors="replace")
                raise OllamaUnavailableError(
                    f"Ollama stream chat error ({resp.status_code}): {body[:300]}"
                )

            async def _iter_chunks() -> AsyncIterator[str]:
                async for line in resp.aiter_lines():
                    if not line:
                        continue
                    try:
                        chunk_data = json.loads(line)
                    except ValueError:
                        continue
                    if isinstance(chunk_data, dict):
                        if chunk_data.get("error"):
                            raise OllamaUnavailableError(str(chunk_data["error"]))
                        msg = chunk_data.get("message")
                        if isinstance(msg, dict):
                            piece = msg.get("content")
                            if isinstance(piece, str) and piece:
                                yield piece
                        if chunk_data.get("done") is True:
                            break

            yield _iter_chunks()
        finally:
            await stream_cm.__aexit__(None, None, None)
