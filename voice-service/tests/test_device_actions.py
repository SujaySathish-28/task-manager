import asyncio
import json

import pytest
from fastapi.testclient import TestClient
from starlette.requests import Request

from app import main
from app.config import settings
from app.routes import voice
from app.services import assistant as assistant_service
from app.services.assistant import AssistantReply
from app.services.assistant_tools import ToolOutcome, execute_tool, tool_definitions
from app.services.device_actions import (
    DeviceAction,
    DeviceActionError,
    DeviceActionRegistry,
    device_action_registry,
    execute_device_action,
)

client = TestClient(main.app)


def _request() -> Request:
    return Request({"type": "http", "method": "POST", "path": "/voice/chat", "headers": []})


def test_device_tools_are_exposed_without_duplicates():
    names = [tool["function"]["name"] for tool in tool_definitions()]
    assert len(names) == len(set(names))

    for name in (
        "open_application",
        "find_contact",
        "initiate_call",
        "uninstall_application",
        "open_system_setting",
    ):
        assert name in device_action_registry.names()
        assert name in names


def test_open_application_queues_validated_device_action():
    outcome = asyncio.run(
        execute_tool("open_application", {"app_name": " YouTube "}, _request())
    )

    assert outcome.device_action is not None
    assert outcome.device_action.action == "open_application"
    assert outcome.device_action.arguments == {"app_name": "YouTube"}
    assert outcome.device_action.requires_confirmation is False
    payload = outcome.device_action.to_payload()
    assert payload["category"] == "android"
    assert payload["permissions"] == []
    assert "id" in payload
    content = json.loads(outcome.content)
    assert content["ok"] is True
    assert content["status"] == "queued_on_device"
    assert content["requires_confirmation"] is False


def test_initiate_call_requires_confirmation_and_contacts_permission():
    action = execute_device_action("initiate_call", {"contact_name": "Mom"})

    assert action.requires_confirmation is True
    assert action.permissions == ("contacts",)
    assert action.arguments == {"contact_name": "Mom"}
    payload = action.to_payload()
    assert payload["requiresConfirmation"] is True
    assert payload["permissions"] == ["contacts"]


def test_uninstall_application_requires_confirmation():
    action = execute_device_action("uninstall_application", {"app_name": "YouTube"})

    assert action.requires_confirmation is True
    assert action.arguments == {"app_name": "YouTube"}


def test_open_system_setting_accepts_only_allowlisted_screens():
    action = execute_device_action("open_system_setting", {"setting": "wifi"})
    assert action.arguments == {"setting": "wifi"}
    assert action.requires_confirmation is False

    with pytest.raises(DeviceActionError):
        execute_device_action("open_system_setting", {"setting": "developer_options"})


@pytest.mark.parametrize(
    ("name", "arguments"),
    [
        ("open_application", {}),
        ("open_application", {"app_name": "YouTube", "package_name": "com.google.android.youtube"}),
        ("initiate_call", {"contact_name": "Mom", "phone_number": "+911234567890"}),
        ("uninstall_application", {"app_name": ""}),
        ("find_contact", {"contact_name": "x" * 101}),
    ],
)
def test_device_action_arguments_are_strictly_validated(name, arguments):
    with pytest.raises(DeviceActionError):
        execute_device_action(name, arguments)


def test_invalid_device_arguments_become_tool_errors():
    outcome = asyncio.run(
        execute_tool("open_application", {"app_name": "YouTube", "package": "x"}, _request())
    )

    assert outcome.device_action is None
    assert json.loads(outcome.content)["ok"] is False


def test_registry_supports_future_action_registration():
    registry = DeviceActionRegistry()
    spec = device_action_registry.get("open_application")

    registry.register(spec)
    assert registry.names() == ("open_application",)
    with pytest.raises(ValueError):
        registry.register(spec)


def test_chat_route_exposes_pending_device_action(monkeypatch):
    action = DeviceAction(
        id="device-1",
        action="initiate_call",
        arguments={"contact_name": "Mom"},
        description="Find Mom and prepare a call.",
        requires_confirmation=True,
        permissions=("contacts",),
    )

    async def fake_chat(*_args, **_kwargs):
        return AssistantReply(
            reply="I'll find Mom.",
            language="en",
            actions=[],
            device_action=action,
        )

    monkeypatch.setattr(voice, "chat_with_assistant", fake_chat)
    response = client.post("/voice/chat", json={"transcript": "Call Mom"})

    assert response.status_code == 200
    data = response.json()["data"]
    assert data["requiresConfirmation"] is True
    assert data["pendingConfirmation"] is None
    assert data["pendingDeviceAction"] == {
        "id": "device-1",
        "action": "initiate_call",
        "category": "android",
        "arguments": {"contact_name": "Mom"},
        "description": "Find Mom and prepare a call.",
        "requiresConfirmation": True,
        "permissions": ["contacts"],
    }


def test_chat_route_marks_non_confirming_device_action(monkeypatch):
    action = DeviceAction(
        id="device-2",
        action="open_application",
        arguments={"app_name": "YouTube"},
        description="Open YouTube.",
        requires_confirmation=False,
    )

    async def fake_chat(*_args, **_kwargs):
        return AssistantReply(reply="Opening YouTube.", language="en", device_action=action)

    monkeypatch.setattr(voice, "chat_with_assistant", fake_chat)
    response = client.post("/voice/chat", json={"transcript": "Open YouTube"})

    data = response.json()["data"]
    assert data["requiresConfirmation"] is False
    assert data["pendingDeviceAction"]["action"] == "open_application"


def test_assistant_collects_device_action_from_tool_call(monkeypatch):
    responses = [
        {
            "role": "assistant",
            "content": "",
            "tool_calls": [
                {
                    "id": "call-open",
                    "type": "function",
                    "function": {
                        "name": "open_application",
                        "arguments": json.dumps({"app_name": "YouTube"}),
                    },
                }
            ],
        },
        {"role": "assistant", "content": "Opening YouTube."},
    ]
    seen = {}

    async def fake_completion(messages, with_tools=True):
        seen["messages"] = list(messages)
        return responses.pop(0)

    async def fake_tool(name, arguments, request, allow_pending=True):
        seen["tool"] = (name, arguments, allow_pending)
        action = DeviceAction(
            id="device-1",
            action=name,
            arguments=arguments,
            description="Open YouTube.",
            requires_confirmation=False,
        )
        return ToolOutcome(
            content=json.dumps({"ok": True, "status": "queued_on_device"}),
            device_action=action,
        )

    monkeypatch.setattr(settings, "llm_provider", "groq")
    monkeypatch.setattr(settings, "llm_model", "test-model")
    monkeypatch.setattr(settings, "llm_api_key", "test-key")
    monkeypatch.setattr(settings, "llm_api_url", "https://example.test/v1/chat/completions")
    monkeypatch.setattr(assistant_service, "_completion", fake_completion)
    monkeypatch.setattr(assistant_service, "execute_tool", fake_tool)

    reply = asyncio.run(
        assistant_service.chat_with_assistant(
            "Open YouTube",
            [],
            "Asia/Kolkata",
            "en",
            _request(),
        )
    )

    assert seen["tool"] == ("open_application", {"app_name": "YouTube"}, True)
    assert reply.device_action.action == "open_application"
    assert reply.pending is None
    assert reply.reply == "Opening YouTube."
    assert any(
        message.get("role") == "tool" and message.get("tool_call_id") == "call-open"
        for message in seen["messages"]
    )
