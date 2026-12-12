"""Authenticated client for the existing Express API.

Every command is forwarded to Express, which owns task/todo execution, ownership
scoping, and CSRF/session validation. This service never issues its own database
or task-management operations.
"""

from __future__ import annotations

import json
from typing import Any

import httpx
from fastapi import HTTPException, Request

from ..config import settings
from ..core.security import forwarded_auth_headers

_TIMEOUT = httpx.Timeout(
    connect=5.0,
    read=settings.request_timeout_seconds,
    write=settings.request_timeout_seconds,
    pool=5.0,
)

_client: httpx.AsyncClient | None = None


def _get_client() -> httpx.AsyncClient:
    global _client
    if _client is None:
        _client = httpx.AsyncClient(
            base_url=settings.backend_api_base_url,
            timeout=_TIMEOUT,
            headers={"Accept": "application/json"},
            follow_redirects=False,
        )
    return _client


async def close_client() -> None:
    global _client
    if _client is not None:
        await _client.aclose()
        _client = None


async def _handle_response(response: httpx.Response) -> dict[str, Any]:
    status = response.status_code
    try:
        data = response.json()
    except json.JSONDecodeError as exc:
        raise HTTPException(status_code=502, detail="Invalid response from backend.") from exc
    if 200 <= status < 300:
        if isinstance(data, dict):
            return data
        return {"success": True, "data": data}
    if status == 401:
        raise HTTPException(status_code=401, detail="Authentication required.")
    if status == 403:
        raise HTTPException(status_code=403, detail="CSRF validation failed or access forbidden.")
    if status == 422:
        err_msg = None
        if isinstance(data, dict):
            err = data.get("error") or {}
            if isinstance(err, dict):
                err_msg = err.get("message")
            if not err_msg:
                err_msg = data.get("message")
        raise HTTPException(status_code=422, detail=err_msg or "Validation failed.")
    if 500 <= status < 600:
        raise HTTPException(status_code=502, detail="Backend server error.")
    raise HTTPException(status_code=status, detail="Backend request failed.")


async def forward_command(request: Request, payload: dict) -> dict[str, Any]:
    headers = forwarded_auth_headers(request)
    headers["Content-Type"] = "application/json"
    try:
        client = _get_client()
        response = await client.post("/voice/command", json=payload, headers=headers)
    except httpx.TimeoutException as exc:
        raise HTTPException(status_code=504, detail="Backend request timed out.") from exc
    except httpx.ConnectError as exc:
        raise HTTPException(status_code=502, detail="Backend could not be reached.") from exc
    except httpx.HTTPError as exc:
        raise HTTPException(status_code=502, detail="Backend request failed.") from exc
    return await _handle_response(response)


async def _request(method: str, path: str, request: Request | None = None, **kwargs: Any) -> dict[str, Any]:
    headers = {}
    if request is not None:
        headers = forwarded_auth_headers(request)
    if "headers" in kwargs:
        headers.update(kwargs.pop("headers") or {})
    headers.setdefault("Accept", "application/json")
    if kwargs.get("json") is not None:
        headers.setdefault("Content-Type", "application/json")
    try:
        client = _get_client()
        response = await client.request(method, path, headers=headers, **kwargs)
    except httpx.TimeoutException as exc:
        raise HTTPException(status_code=504, detail="Backend request timed out.") from exc
    except httpx.ConnectError as exc:
        raise HTTPException(status_code=502, detail="Backend could not be reached.") from exc
    except httpx.HTTPError as exc:
        raise HTTPException(status_code=502, detail="Backend request failed.") from exc
    return await _handle_response(response)


async def list_tasks(request: Request, params: dict[str, Any] | None = None) -> dict[str, Any]:
    return await _request("GET", "/tasks", request=request, params=params or {})


async def create_task(request: Request, body: dict[str, Any]) -> dict[str, Any]:
    return await _request("POST", "/tasks", request=request, json=body)


async def get_task(request: Request, task_id: str) -> dict[str, Any]:
    return await _request("GET", f"/tasks/{task_id}", request=request)


async def update_task(request: Request, task_id: str, body: dict[str, Any]) -> dict[str, Any]:
    return await _request("PATCH", f"/tasks/{task_id}", request=request, json=body)


async def delete_task(request: Request, task_id: str) -> dict[str, Any]:
    return await _request("DELETE", f"/tasks/{task_id}", request=request)


async def list_todo_lists(request: Request) -> dict[str, Any]:
    return await _request("GET", "/todo-lists", request=request)


async def create_todo_list(request: Request, body: dict[str, Any]) -> dict[str, Any]:
    return await _request("POST", "/todo-lists", request=request, json=body)


async def get_todo_list(request: Request, list_id: str) -> dict[str, Any]:
    return await _request("GET", f"/todo-lists/{list_id}", request=request)


async def update_todo_list(request: Request, list_id: str, body: dict[str, Any]) -> dict[str, Any]:
    return await _request("PATCH", f"/todo-lists/{list_id}", request=request, json=body)


async def delete_todo_list(request: Request, list_id: str) -> dict[str, Any]:
    return await _request("DELETE", f"/todo-lists/{list_id}", request=request)


async def create_todo_item(request: Request, list_id: str, body: dict[str, Any]) -> dict[str, Any]:
    return await _request("POST", f"/todo-lists/{list_id}/items", request=request, json=body)


async def update_todo_item(request: Request, list_id: str, item_id: str, body: dict[str, Any]) -> dict[str, Any]:
    return await _request("PATCH", f"/todo-lists/{list_id}/items/{item_id}", request=request, json=body)


async def delete_todo_item(request: Request, list_id: str, item_id: str) -> dict[str, Any]:
    return await _request("DELETE", f"/todo-lists/{list_id}/items/{item_id}", request=request)
