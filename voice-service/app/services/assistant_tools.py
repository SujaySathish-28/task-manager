"""Allowlisted tools the general assistant can call.

The LLM only ever provides human-friendly names (task titles, list names, item
titles).  This module resolves those names against the authenticated Express API
and executes the corresponding request, so a model can never inject a database
query or choose an arbitrary object ID.
"""

from __future__ import annotations

import json
import logging
import re
import secrets
import time
from dataclasses import dataclass
from datetime import datetime
from typing import Any, Literal

from fastapi import HTTPException, Request
from pydantic import BaseModel, ConfigDict, Field, ValidationError, model_validator

from ..config import settings
from . import task_client
from .device_actions import (
    DeviceActionError,
    device_tool_definitions,
    execute_device_action,
    is_device_action,
)

logger = logging.getLogger(__name__)

MAX_LIST_RESULTS = 50
PENDING_LIMIT = 50


class _ToolModel(BaseModel):
    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)


class NoArgs(_ToolModel):
    pass


class ListTasksArgs(_ToolModel):
    status: Literal["Pending", "In Progress", "Completed"] | None = None
    query: str | None = Field(default=None, max_length=160)
    date_from: str | None = Field(default=None, max_length=40)
    date_to: str | None = Field(default=None, max_length=40)


class CreateTaskArgs(_ToolModel):
    title: str = Field(min_length=1, max_length=160)
    due_datetime: str | None = Field(default=None, max_length=40)
    description: str | None = Field(default=None, max_length=2000)
    priority: Literal["Low", "Medium", "High"] | None = None
    status: Literal["Pending", "In Progress", "Completed"] | None = None


class UpdateTaskArgs(_ToolModel):
    title: str = Field(min_length=1, max_length=160)
    new_title: str | None = Field(default=None, max_length=160)
    due_datetime: str | None = Field(default=None, max_length=40)
    description: str | None = Field(default=None, max_length=2000)
    priority: Literal["Low", "Medium", "High"] | None = None
    status: Literal["Pending", "In Progress", "Completed"] | None = None

    @model_validator(mode="after")
    def _has_change(self) -> "UpdateTaskArgs":
        if not any(
            value is not None
            for value in (self.new_title, self.due_datetime, self.description, self.priority, self.status)
        ):
            raise ValueError("provide at least one field to update")
        return self


class TaskTitleArgs(_ToolModel):
    title: str = Field(min_length=1, max_length=160)


class ListNameArgs(_ToolModel):
    name: str = Field(min_length=1, max_length=100)


class RenameListArgs(_ToolModel):
    name: str = Field(min_length=1, max_length=100)
    new_name: str = Field(min_length=1, max_length=100)


class TodoItemArgs(_ToolModel):
    list_name: str = Field(min_length=1, max_length=100)
    title: str = Field(min_length=1, max_length=200)


class RenameTodoItemArgs(TodoItemArgs):
    new_title: str = Field(min_length=1, max_length=200)


class PendingAction(BaseModel):
    id: str
    tool: str
    arguments: dict[str, Any]
    description: str
    created_at: float


@dataclass(slots=True)
class ToolOutcome:
    content: str
    action: dict[str, Any] | None = None
    pending: PendingAction | None = None
    summary: str | None = None
    device_action: Any | None = None


_pending_actions: dict[str, PendingAction] = {}


def _json(data: Any) -> str:
    return json.dumps(data, ensure_ascii=False, separators=(",", ":"))


def _error(message: str, **extra: Any) -> ToolOutcome:
    return ToolOutcome(content=_json({"ok": False, "error": message, **extra}))


def _normalise_datetime(value: str | None) -> str | None:
    if not value:
        return None
    try:
        return datetime.fromisoformat(value.replace("Z", "+00:00")).isoformat()
    except ValueError as exc:
        raise ValueError("due_datetime must be an ISO-8601 date-time") from exc


def _task_summary(task: dict[str, Any]) -> dict[str, Any]:
    return {
        "title": task.get("title"),
        "status": task.get("status"),
        "priority": task.get("priority"),
        "due": task.get("dueDateTime"),
    }


def _item_summary(item: dict[str, Any]) -> dict[str, Any]:
    return {"title": item.get("title"), "completed": item.get("isCompleted")}


def _normalise(value: str) -> str:
    return re.sub(r"\s+", " ", value.casefold()).strip()


def _best_match(candidates: list[dict[str, Any]], query: str, field: str) -> tuple[dict[str, Any] | None, list[str]]:
    """Return one unambiguous candidate, or the competing names."""
    wanted = _normalise(query)
    if not wanted:
        return None, []
    exact = [item for item in candidates if _normalise(str(item.get(field) or "")) == wanted]
    if len(exact) == 1:
        return exact[0], []
    if len(exact) > 1:
        return None, [str(item.get(field) or "") for item in exact]

    partial = [item for item in candidates if wanted in _normalise(str(item.get(field) or ""))]
    if len(partial) == 1:
        return partial[0], []
    if partial:
        return None, [str(item.get(field) or "") for item in partial[:5]]
    return None, []


async def _list_tasks(request: Request, params: dict[str, Any] | None = None) -> list[dict[str, Any]]:
    response = await task_client.list_tasks(request, {"limit": 100, **(params or {})})
    return response.get("data", {}).get("tasks", []) or []


async def _list_lists(request: Request) -> list[dict[str, Any]]:
    response = await task_client.list_todo_lists(request)
    return response.get("data", {}).get("lists", []) or []


async def _list_detail(request: Request, list_id: str) -> dict[str, Any]:
    response = await task_client.get_todo_list(request, list_id)
    return response.get("data", {}) or {}


async def _resolve_task(request: Request, title: str) -> tuple[dict[str, Any] | None, ToolOutcome | None]:
    tasks = await _list_tasks(request, {"search": title})
    match, matches = _best_match(tasks, title, "title")
    if match:
        return match, None
    if matches:
        return None, _error("multiple tasks matched", matches=matches)
    return None, _error("task not found", title=title)


async def _resolve_list(request: Request, name: str) -> tuple[dict[str, Any] | None, ToolOutcome | None]:
    lists = await _list_lists(request)
    match, matches = _best_match(lists, name, "name")
    if match:
        return match, None
    if matches:
        return None, _error("multiple To-Do lists matched", matches=matches)
    return None, _error("To-Do list not found", name=name)


async def _resolve_item(
    request: Request, list_id: str, title: str
) -> tuple[dict[str, Any] | None, ToolOutcome | None]:
    detail = await _list_detail(request, list_id)
    items = detail.get("items", []) or []
    match, matches = _best_match(items, title, "title")
    if match:
        return match, None
    if matches:
        return None, _error("multiple To-Do items matched", matches=matches)
    return None, _error("To-Do item not found", title=title)


def _pending(tool: str, arguments: dict[str, Any], description: str) -> PendingAction:
    now = time.time()
    cutoff = now - settings.assistant_pending_ttl_seconds
    expired = [key for key, value in _pending_actions.items() if value.created_at < cutoff]
    for key in expired:
        _pending_actions.pop(key, None)
    while len(_pending_actions) >= PENDING_LIMIT:
        _pending_actions.pop(next(iter(_pending_actions)))
    action = PendingAction(
        id=secrets.token_urlsafe(18),
        tool=tool,
        arguments=arguments,
        description=description,
        created_at=now,
    )
    _pending_actions[action.id] = action
    return action


def _action(tool: str, summary: str, status: str = "completed") -> dict[str, Any]:
    return {"tool": tool, "status": status, "summary": summary}


def _pending_outcome(pending: PendingAction, tool: str) -> ToolOutcome:
    return ToolOutcome(
        content=_json(
            {
                "ok": True,
                "pending_confirmation": True,
                "tool": tool,
                "description": pending.description,
                "message": "Ask the user to confirm this destructive action before it is executed.",
            }
        ),
        action=_action(tool, pending.description, "pending_confirmation"),
        pending=pending,
        summary=pending.description,
    )


async def _list_tasks_tool(args: ListTasksArgs, request: Request, _allow_pending: bool) -> ToolOutcome:
    params: dict[str, Any] = {"limit": MAX_LIST_RESULTS}
    if args.status:
        params["status"] = args.status
    if args.query:
        params["search"] = args.query
    if args.date_from:
        params["dateFrom"] = args.date_from
    if args.date_to:
        params["dateTo"] = args.date_to
    response = await task_client.list_tasks(request, params)
    tasks = response.get("data", {}).get("tasks", []) or []
    return ToolOutcome(
        content=_json({"ok": True, "count": len(tasks), "tasks": [_task_summary(task) for task in tasks]}),
    )


async def _create_task_tool(args: CreateTaskArgs, request: Request, _allow_pending: bool) -> ToolOutcome:
    body: dict[str, Any] = {"title": args.title}
    due = _normalise_datetime(args.due_datetime)
    if due:
        body["dueDateTime"] = due
    if args.description is not None:
        body["description"] = args.description
    if args.priority:
        body["priority"] = args.priority
    if args.status:
        body["status"] = args.status
    response = await task_client.create_task(request, body)
    task = response.get("data", {}).get("task", {}) or {}
    summary = f'Created the task "{args.title}".'
    return ToolOutcome(
        content=_json({"ok": True, "task": _task_summary(task), "message": summary}),
        action=_action("create_task", summary),
        summary=summary,
    )


async def _update_task_tool(args: UpdateTaskArgs, request: Request, _allow_pending: bool) -> ToolOutcome:
    task, failure = await _resolve_task(request, args.title)
    if failure:
        return failure
    body: dict[str, Any] = {}
    if args.new_title is not None:
        body["title"] = args.new_title
    if args.description is not None:
        body["description"] = args.description
    if args.due_datetime is not None:
        body["dueDateTime"] = _normalise_datetime(args.due_datetime)
    if args.priority is not None:
        body["priority"] = args.priority
    if args.status is not None:
        body["status"] = args.status
    response = await task_client.update_task(request, str(task.get("_id")), body)
    updated = response.get("data", {}).get("task", {}) or {}
    summary = f'Updated the task "{args.title}".'
    return ToolOutcome(
        content=_json({"ok": True, "task": _task_summary(updated), "message": summary}),
        action=_action("update_task", summary),
        summary=summary,
    )


async def _complete_task_tool(args: TaskTitleArgs, request: Request, _allow_pending: bool) -> ToolOutcome:
    task, failure = await _resolve_task(request, args.title)
    if failure:
        return failure
    response = await task_client.update_task(request, str(task.get("_id")), {"status": "Completed"})
    updated = response.get("data", {}).get("task", {}) or {}
    summary = f'Marked the task "{args.title}" as completed.'
    return ToolOutcome(
        content=_json({"ok": True, "task": _task_summary(updated), "message": summary}),
        action=_action("complete_task", summary),
        summary=summary,
    )


async def _delete_task_tool(args: TaskTitleArgs, request: Request, allow_pending: bool) -> ToolOutcome:
    if not allow_pending:
        return _error("another confirmation is already pending")
    task, failure = await _resolve_task(request, args.title)
    if failure:
        return failure
    description = f'Delete the task "{task.get("title") or args.title}".'
    pending = _pending("delete_task", {"task_id": str(task.get("_id")), "title": str(task.get("title") or args.title)}, description)
    return _pending_outcome(pending, "delete_task")


async def _list_lists_tool(_args: NoArgs, request: Request, _allow_pending: bool) -> ToolOutcome:
    lists = await _list_lists(request)
    return ToolOutcome(
        content=_json(
            {
                "ok": True,
                "count": len(lists),
                "lists": [
                    {"name": item.get("name"), "progress": item.get("progress")}
                    for item in lists
                ],
            }
        ),
    )


async def _list_items_tool(args: ListNameArgs, request: Request, _allow_pending: bool) -> ToolOutcome:
    todo_list, failure = await _resolve_list(request, args.name)
    if failure:
        return failure
    detail = await _list_detail(request, str(todo_list.get("_id")))
    items = detail.get("items", []) or []
    return ToolOutcome(
        content=_json(
            {
                "ok": True,
                "list": detail.get("list", {}).get("name"),
                "count": len(items),
                "items": [_item_summary(item) for item in items],
                "progress": detail.get("progress"),
            }
        ),
    )


async def _create_list_tool(args: ListNameArgs, request: Request, _allow_pending: bool) -> ToolOutcome:
    response = await task_client.create_todo_list(request, {"name": args.name})
    todo_list = response.get("data", {}).get("list", {}) or {}
    summary = f'Created the To-Do list "{args.name}".'
    return ToolOutcome(
        content=_json({"ok": True, "list": {"name": todo_list.get("name")}, "message": summary}),
        action=_action("create_todo_list", summary),
        summary=summary,
    )


async def _rename_list_tool(args: RenameListArgs, request: Request, _allow_pending: bool) -> ToolOutcome:
    todo_list, failure = await _resolve_list(request, args.name)
    if failure:
        return failure
    response = await task_client.update_todo_list(request, str(todo_list.get("_id")), {"name": args.new_name})
    updated = response.get("data", {}).get("list", {}) or {}
    summary = f'Renamed the To-Do list "{args.name}" to "{args.new_name}".'
    return ToolOutcome(
        content=_json({"ok": True, "list": {"name": updated.get("name")}, "message": summary}),
        action=_action("rename_todo_list", summary),
        summary=summary,
    )


async def _delete_list_tool(args: ListNameArgs, request: Request, allow_pending: bool) -> ToolOutcome:
    if not allow_pending:
        return _error("another confirmation is already pending")
    todo_list, failure = await _resolve_list(request, args.name)
    if failure:
        return failure
    description = f'Delete the To-Do list "{todo_list.get("name") or args.name}" and all of its items.'
    pending = _pending(
        "delete_todo_list",
        {"list_id": str(todo_list.get("_id")), "name": str(todo_list.get("name") or args.name)},
        description,
    )
    return _pending_outcome(pending, "delete_todo_list")


async def _add_item_tool(args: TodoItemArgs, request: Request, _allow_pending: bool) -> ToolOutcome:
    todo_list, failure = await _resolve_list(request, args.list_name)
    if failure:
        return failure
    response = await task_client.create_todo_item(request, str(todo_list.get("_id")), {"title": args.title})
    item = response.get("data", {}).get("item", {}) or {}
    summary = f'Added "{args.title}" to the To-Do list "{args.list_name}".'
    return ToolOutcome(
        content=_json({"ok": True, "item": _item_summary(item), "message": summary}),
        action=_action("add_todo_item", summary),
        summary=summary,
    )


async def _update_item_tool(args: RenameTodoItemArgs, request: Request, _allow_pending: bool) -> ToolOutcome:
    todo_list, failure = await _resolve_list(request, args.list_name)
    if failure:
        return failure
    item, failure = await _resolve_item(request, str(todo_list.get("_id")), args.title)
    if failure:
        return failure
    response = await task_client.update_todo_item(
        request,
        str(todo_list.get("_id")),
        str(item.get("_id")),
        {"title": args.new_title},
    )
    updated = response.get("data", {}).get("item", {}) or {}
    summary = f'Renamed the To-Do item "{args.title}" to "{args.new_title}".'
    return ToolOutcome(
        content=_json({"ok": True, "item": _item_summary(updated), "message": summary}),
        action=_action("update_todo_item", summary),
        summary=summary,
    )


async def _complete_item_tool(args: TodoItemArgs, request: Request, _allow_pending: bool) -> ToolOutcome:
    todo_list, failure = await _resolve_list(request, args.list_name)
    if failure:
        return failure
    item, failure = await _resolve_item(request, str(todo_list.get("_id")), args.title)
    if failure:
        return failure
    response = await task_client.update_todo_item(
        request,
        str(todo_list.get("_id")),
        str(item.get("_id")),
        {"isCompleted": True},
    )
    updated = response.get("data", {}).get("item", {}) or {}
    summary = f'Marked "{args.title}" as completed in "{args.list_name}".'
    return ToolOutcome(
        content=_json({"ok": True, "item": _item_summary(updated), "message": summary}),
        action=_action("complete_todo_item", summary),
        summary=summary,
    )


async def _delete_item_tool(args: TodoItemArgs, request: Request, allow_pending: bool) -> ToolOutcome:
    if not allow_pending:
        return _error("another confirmation is already pending")
    todo_list, failure = await _resolve_list(request, args.list_name)
    if failure:
        return failure
    item, failure = await _resolve_item(request, str(todo_list.get("_id")), args.title)
    if failure:
        return failure
    description = f'Delete the To-Do item "{item.get("title") or args.title}" from "{todo_list.get("name") or args.list_name}".'
    pending = _pending(
        "delete_todo_item",
        {
            "list_id": str(todo_list.get("_id")),
            "item_id": str(item.get("_id")),
            "title": str(item.get("title") or args.title),
            "list_name": str(todo_list.get("name") or args.list_name),
        },
        description,
    )
    return _pending_outcome(pending, "delete_todo_item")


_MODELS: dict[str, type[_ToolModel]] = {
    "list_tasks": ListTasksArgs,
    "create_task": CreateTaskArgs,
    "update_task": UpdateTaskArgs,
    "complete_task": TaskTitleArgs,
    "delete_task": TaskTitleArgs,
    "list_todo_lists": NoArgs,
    "list_todo_items": ListNameArgs,
    "create_todo_list": ListNameArgs,
    "rename_todo_list": RenameListArgs,
    "delete_todo_list": ListNameArgs,
    "add_todo_item": TodoItemArgs,
    "update_todo_item": RenameTodoItemArgs,
    "complete_todo_item": TodoItemArgs,
    "delete_todo_item": TodoItemArgs,
}

_DISPATCH = {
    "list_tasks": _list_tasks_tool,
    "create_task": _create_task_tool,
    "update_task": _update_task_tool,
    "complete_task": _complete_task_tool,
    "delete_task": _delete_task_tool,
    "list_todo_lists": _list_lists_tool,
    "list_todo_items": _list_items_tool,
    "create_todo_list": _create_list_tool,
    "rename_todo_list": _rename_list_tool,
    "delete_todo_list": _delete_list_tool,
    "add_todo_item": _add_item_tool,
    "update_todo_item": _update_item_tool,
    "complete_todo_item": _complete_item_tool,
    "delete_todo_item": _delete_item_tool,
}


def tool_definitions() -> list[dict[str, Any]]:
    """OpenAI-compatible function definitions for the assistant."""
    task_title = {"type": "string", "description": "Task title as the user said it."}
    due = {"type": "string", "description": "ISO-8601 date-time with offset, resolved in the user's timezone."}
    priority = {"type": "string", "enum": ["Low", "Medium", "High"]}
    status = {"type": "string", "enum": ["Pending", "In Progress", "Completed"]}
    list_name = {"type": "string", "description": "To-Do list name as the user said it."}
    item_title = {"type": "string", "description": "To-Do item title as the user said it."}
    parameters = lambda properties, required: {  # noqa: E731 - small schema helper
        "type": "object",
        "properties": properties,
        "required": required,
        "additionalProperties": False,
    }

    def function(name: str, description: str, properties: dict[str, Any], required: list[str]) -> dict[str, Any]:
        return {
            "type": "function",
            "function": {
                "name": name,
                "description": description,
                "parameters": parameters(properties, required),
            },
        }

    return [
        function(
            "list_tasks",
            "List the user's scheduled tasks. Use for questions about what is pending, due, or completed.",
            {"status": status, "query": {"type": "string"}, "date_from": {"type": "string"}, "date_to": {"type": "string"}},
            [],
        ),
        function(
            "create_task",
            "Create a scheduled task.",
            {"title": task_title, "due_datetime": due, "description": {"type": "string"}, "priority": priority, "status": status},
            ["title"],
        ),
        function(
            "update_task",
            "Update an existing scheduled task. The task is resolved by its current title.",
            {"title": task_title, "new_title": {"type": "string"}, "due_datetime": due, "description": {"type": "string"}, "priority": priority, "status": status},
            ["title"],
        ),
        function(
            "complete_task",
            "Mark an existing scheduled task as completed. The task is resolved by its title.",
            {"title": task_title},
            ["title"],
        ),
        function(
            "delete_task",
            "Delete an existing scheduled task. This requires user confirmation.",
            {"title": task_title},
            ["title"],
        ),
        function(
            "list_todo_lists",
            "List the user's To-Do lists with their completion progress.",
            {},
            [],
        ),
        function(
            "list_todo_items",
            "List the items in a named To-Do list.",
            {"name": list_name},
            ["name"],
        ),
        function(
            "create_todo_list",
            "Create a new To-Do list.",
            {"name": list_name},
            ["name"],
        ),
        function(
            "rename_todo_list",
            "Rename an existing To-Do list.",
            {"name": list_name, "new_name": {"type": "string"}},
            ["name", "new_name"],
        ),
        function(
            "delete_todo_list",
            "Delete a To-Do list and all of its items. This requires user confirmation.",
            {"name": list_name},
            ["name"],
        ),
        function(
            "add_todo_item",
            "Add an item to an existing To-Do list.",
            {"list_name": list_name, "title": item_title},
            ["list_name", "title"],
        ),
        function(
            "update_todo_item",
            "Rename an item in a named To-Do list.",
            {"list_name": list_name, "title": item_title, "new_title": {"type": "string"}},
            ["list_name", "title", "new_title"],
        ),
        function(
            "complete_todo_item",
            "Mark an item in a named To-Do list as completed.",
            {"list_name": list_name, "title": item_title},
            ["list_name", "title"],
        ),
        function(
            "delete_todo_item",
            "Delete an item from a named To-Do list. This requires user confirmation.",
            {"list_name": list_name, "title": item_title},
            ["list_name", "title"],
        ),
        *device_tool_definitions(),
    ]


async def execute_tool(
    name: str,
    arguments: dict[str, Any],
    request: Request,
    allow_pending: bool = True,
) -> ToolOutcome:
    """Validate and execute one tool call, returning content for the model."""
    if is_device_action(name):
        try:
            device_action = execute_device_action(name, arguments)
        except DeviceActionError as exc:
            return _error(str(exc))
        return ToolOutcome(
            content=_json(
                {
                    "ok": True,
                    "status": "queued_on_device",
                    "action": device_action.action,
                    "description": device_action.description,
                    "requires_confirmation": device_action.requires_confirmation,
                    "message": (
                        "The Android app will carry this out on the device after your reply. "
                        "Do not claim it is already completed."
                    ),
                }
            ),
            device_action=device_action,
        )
    model = _MODELS.get(name)
    handler = _DISPATCH.get(name)
    if model is None or handler is None:
        return _error("unsupported tool")
    try:
        args = model.model_validate(arguments)
    except ValidationError as exc:
        first = exc.errors()[0] if exc.errors() else {}
        message = first.get("msg", "invalid arguments")
        return _error(f"invalid arguments: {message}")
    try:
        return await handler(args, request, allow_pending)
    except HTTPException as exc:
        if exc.status_code in {401, 403}:
            raise
        logger.info("Assistant tool %s failed with HTTP %s", name, exc.status_code)
        return _error(str(exc.detail))
    except ValueError as exc:
        return _error(str(exc))
    except Exception:  # noqa: BLE001 - provider/tool failures become model-visible errors
        logger.exception("Assistant tool %s failed", name)
        return _error("the task service request failed")


async def confirm_action(action_id: str, request: Request) -> ToolOutcome:
    """Execute a pending destructive action, one time only."""
    pending = _pending_actions.pop(action_id, None)
    if pending is None:
        raise HTTPException(status_code=404, detail="This confirmation has expired or was already used.")
    if time.time() - pending.created_at > settings.assistant_pending_ttl_seconds:
        raise HTTPException(status_code=410, detail="This confirmation has expired.")

    if pending.tool == "delete_task":
        title = pending.arguments.get("title", "task")
        await task_client.delete_task(request, str(pending.arguments.get("task_id")))
        summary = f'Deleted the task "{title}".'
    elif pending.tool == "delete_todo_list":
        name = pending.arguments.get("name", "To-Do list")
        await task_client.delete_todo_list(request, str(pending.arguments.get("list_id")))
        summary = f'Deleted the To-Do list "{name}".'
    elif pending.tool == "delete_todo_item":
        title = pending.arguments.get("title", "item")
        await task_client.delete_todo_item(
            request,
            str(pending.arguments.get("list_id")),
            str(pending.arguments.get("item_id")),
        )
        summary = f'Deleted the To-Do item "{title}".'
    else:  # pragma: no cover - only the three destructive tools create pending actions
        raise HTTPException(status_code=400, detail="This action cannot be confirmed.")

    return ToolOutcome(
        content=_json({"ok": True, "message": summary}),
        action=_action(pending.tool, summary),
        summary=summary,
    )
