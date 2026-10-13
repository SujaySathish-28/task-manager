"""Authenticated client for the existing Express API.

Every command is forwarded to Express, which owns task/todo execution, ownership
scoping, and CSRF/session validation.  This service never issues its own database
or task-management operations.
"""

from __future__ import annotations

import httpx
from fastapi import HTTPException, Request

from ..config import settings
from ..core.security import forwarded_auth_headers


async def forward_command(request: Request, payload: dict) -> dict:
    headers = forwarded_auth_headers(request)
    headers["Content-Type"] = "application/json"
    try:
        timeout = httpx.Timeout(settings.request_timeout_seconds)
        async with httpx.AsyncClient(base_url=settings.express_api_base_url, timeout=timeout) as client:
            response = await client.post("/voice/command", json=payload, headers=headers)
    except httpx.TimeoutException as exc:
        raise HTTPException(status_code=504, detail="Express API request timed out.") from exc
    except httpx.HTTPError as exc:
        raise HTTPException(status_code=502, detail="Express API could not be reached.") from exc
    if response.status_code >= 400:
        raise HTTPException(status_code=response.status_code, detail=response.json().get("error", {}).get("message", "Express API request failed."))
    return response.json()