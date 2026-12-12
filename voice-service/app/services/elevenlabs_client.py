"""Shared ElevenLabs HTTP client.

Reusing one connection pool removes a TLS handshake from every STT and TTS
request, which is a meaningful part of the end-to-end voice latency.
"""

from __future__ import annotations

import httpx

from ..config import settings

_client: httpx.AsyncClient | None = None


def get_client() -> httpx.AsyncClient:
    global _client
    if _client is None:
        _client = httpx.AsyncClient(
            base_url="https://api.elevenlabs.io",
            headers={"xi-api-key": settings.elevenlabs_api_key},
            timeout=httpx.Timeout(settings.elevenlabs_timeout_seconds, connect=5.0),
            limits=httpx.Limits(max_connections=20, max_keepalive_connections=10),
        )
    return _client


async def close_client() -> None:
    global _client
    if _client is not None:
        await _client.aclose()
        _client = None
