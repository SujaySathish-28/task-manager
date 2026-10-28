import asyncio
import json

import pytest
from fastapi import HTTPException
from starlette.requests import Request

from app.services import assistant_tools
from app.services.assistant_tools import confirm_action, execute_tool


def _request() -> Request:
    return Request({"type": "http", "method": "POST", "path": "/voice/chat", "headers": []})


@pytest.fixture(autouse=True)
def clear_pending_actions():
    assistant_tools._pending_actions.clear()
    yield
    assistant_tools._pending_actions.clear()


def test_create_task_forwards_validated_body(monkeypatch):
    captured = {}

    async def fake_create(request, body):
        captured["body"] = body
        return {"data": {"task": {"title": body["title"], "status": "Pending", "priority": "Medium", "dueDateTime": body.get("dueDateTime")}}}

    monkeypatch.setattr(assistant_tools.task_client, "create_task", fake_create)
    outcome = asyncio.run(
        execute_tool(
            "create_task",
            {"title": "Study", "due_datetime": "2026-11-01T17:00:00+05:30", "priority": "High"},
            _request(),
        )
    )

    assert json.loads(outcome.content)["ok"] is True
    assert captured["body"]["title"] == "Study"
    assert captured["body"]["priority"] == "High"
    assert captured["body"]["dueDateTime"].startswith("2026-11-01T17:00:00")
    assert outcome.action["tool"] == "create_task"


def test_update_task_resolves_title_before_patching(monkeypatch):
    captured = {}

    async def fake_list(request, params):
        assert params["search"] == "Study"
        return {"data": {"tasks": [{"_id": "507f1f77bcf86cd799439011", "title": "Study", "status": "Pending"}]}}

    async def fake_update(request, task_id, body):
        captured["task_id"] = task_id
        captured["body"] = body
        return {"data": {"task": {"title": "Study", "status": "In Progress"}}}

    monkeypatch.setattr(assistant_tools.task_client, "list_tasks", fake_list)
    monkeypatch.setattr(assistant_tools.task_client, "update_task", fake_update)
    outcome = asyncio.run(
        execute_tool("update_task", {"title": "Study", "status": "In Progress"}, _request())
    )

    assert json.loads(outcome.content)["ok"] is True
    assert captured["task_id"] == "507f1f77bcf86cd799439011"
    assert captured["body"] == {"status": "In Progress"}


def test_ambiguous_title_is_not_executed(monkeypatch):
    async def fake_list(request, params):
        return {
            "data": {
                "tasks": [
                    {"_id": "1", "title": "Study Java"},
                    {"_id": "2", "title": "Study Python"},
                ]
            }
        }

    monkeypatch.setattr(assistant_tools.task_client, "list_tasks", fake_list)
    outcome = asyncio.run(execute_tool("complete_task", {"title": "Study"}, _request()))

    payload = json.loads(outcome.content)
    assert payload["ok"] is False
    assert payload["error"] == "multiple tasks matched"
    assert payload["matches"] == ["Study Java", "Study Python"]


def test_delete_task_requires_confirmation_then_deletes(monkeypatch):
    async def fake_list(request, params):
        return {"data": {"tasks": [{"_id": "507f1f77bcf86cd799439011", "title": "Study"}]}}

    deleted = {}

    async def fake_delete(request, task_id):
        deleted["task_id"] = task_id
        return {"data": {"task": {"title": "Study"}}}

    monkeypatch.setattr(assistant_tools.task_client, "list_tasks", fake_list)
    monkeypatch.setattr(assistant_tools.task_client, "delete_task", fake_delete)

    outcome = asyncio.run(execute_tool("delete_task", {"title": "Study"}, _request()))
    assert outcome.pending is not None
    assert deleted == {}

    confirmed = asyncio.run(confirm_action(outcome.pending.id, _request()))
    assert deleted["task_id"] == "507f1f77bcf86cd799439011"
    assert confirmed.summary == 'Deleted the task "Study".'


def test_pending_confirmation_is_single_use(monkeypatch):
    async def fake_list(request, params):
        return {"data": {"tasks": [{"_id": "507f1f77bcf86cd799439011", "title": "Study"}]}}

    async def fake_delete(request, task_id):
        return {"data": {}}

    monkeypatch.setattr(assistant_tools.task_client, "list_tasks", fake_list)
    monkeypatch.setattr(assistant_tools.task_client, "delete_task", fake_delete)

    outcome = asyncio.run(execute_tool("delete_task", {"title": "Study"}, _request()))
    asyncio.run(confirm_action(outcome.pending.id, _request()))

    with pytest.raises(HTTPException) as error:
        asyncio.run(confirm_action(outcome.pending.id, _request()))
    assert error.value.status_code == 404


def test_list_todo_lists_accepts_no_arguments(monkeypatch):
    async def fake_lists(request):
        return {"data": {"lists": [{"name": "Groceries", "progress": {"completed": 1, "total": 3}}]}}

    monkeypatch.setattr(assistant_tools.task_client, "list_todo_lists", fake_lists)
    outcome = asyncio.run(execute_tool("list_todo_lists", {}, _request()))

    assert json.loads(outcome.content)["lists"][0]["name"] == "Groceries"


def test_unknown_tool_is_rejected(monkeypatch):
    outcome = asyncio.run(execute_tool("drop_database", {}, _request()))
    assert json.loads(outcome.content)["ok"] is False


def test_extra_tool_arguments_are_rejected(monkeypatch):
    outcome = asyncio.run(
        execute_tool("create_task", {"title": "Study", "userId": "attacker"}, _request())
    )
    payload = json.loads(outcome.content)
    assert payload["ok"] is False
    assert "invalid arguments" in payload["error"]


def test_auth_errors_are_not_swallowed(monkeypatch):
    async def fake_lists(request):
        raise HTTPException(status_code=401, detail="Authentication required.")

    monkeypatch.setattr(assistant_tools.task_client, "list_todo_lists", fake_lists)
    with pytest.raises(HTTPException) as error:
        asyncio.run(execute_tool("list_todo_lists", {}, _request()))
    assert error.value.status_code == 401
