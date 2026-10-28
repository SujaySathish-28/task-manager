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
from app.services.assistant_tools import PendingAction, ToolOutcome

client = TestClient(main.app)


def _request() -> Request:
    return Request({"type": "http", "method": "POST", "path": "/voice/chat", "headers": []})


@pytest.fixture(autouse=True)
def clear_pending_actions():
    from app.services import assistant_tools

    assistant_tools._pending_actions.clear()
    yield
    assistant_tools._pending_actions.clear()


def test_chat_returns_general_reply(monkeypatch):
    async def fake_chat(*_args, **_kwargs):
        return AssistantReply(reply="Paris is the capital of France.", language="en", actions=[])

    monkeypatch.setattr(voice, "chat_with_assistant", fake_chat)
    response = client.post(
        "/voice/chat",
        json={"transcript": "What is the capital of France?", "timezone": "Asia/Kolkata"},
    )

    assert response.status_code == 200
    body = response.json()
    assert body["success"] is True
    assert body["data"]["reply"].startswith("Paris")
    assert body["data"]["transcript"] == "What is the capital of France?"
    assert body["data"]["pendingConfirmation"] is None
    assert body["data"]["language"] == "en"


def test_chat_audio_is_transcribed_and_forwarded(monkeypatch):
    captured = {}

    async def fake_transcribe(file, language=None):
        from app.services.speech import TranscriptionResult

        captured["language"] = language
        captured["filename"] = file.filename
        return TranscriptionResult(text="Tell me a fun fact", language="hi", language_name="Hindi")

    async def fake_chat(transcript, history, timezone, language, request):
        captured["chat"] = {
            "transcript": transcript,
            "history": history,
            "timezone": timezone,
            "language": language,
        }
        return AssistantReply(reply="Here is a fact.", language="hi", actions=[])

    monkeypatch.setattr(voice, "transcribe_audio", fake_transcribe)
    monkeypatch.setattr(voice, "chat_with_assistant", fake_chat)
    response = client.post(
        "/voice/chat",
        files={"file": ("clip.webm", b"audio-bytes", "audio/webm")},
        data={"timezone": "Asia/Kolkata", "language": "hi"},
    )

    assert response.status_code == 200
    assert captured["filename"] == "clip.webm"
    assert captured["language"] == "hi"
    assert captured["chat"]["transcript"] == "Tell me a fun fact"
    assert captured["chat"]["language"] == "hi"
    assert response.json()["data"]["languageName"] == "Hindi"


def test_chat_pending_confirmation_is_exposed(monkeypatch):
    pending = PendingAction(
        id="pending-1",
        tool="delete_task",
        arguments={"task_id": "abc", "title": "Study"},
        description='Delete the task "Study".',
        created_at=0.0,
    )

    async def fake_chat(*_args, **_kwargs):
        return AssistantReply(
            reply='Delete the task "Study"?',
            language="en",
            pending=pending,
            actions=[{"tool": "delete_task", "status": "pending_confirmation"}],
        )

    monkeypatch.setattr(voice, "chat_with_assistant", fake_chat)
    response = client.post("/voice/chat", json={"transcript": "Delete Study"})

    assert response.status_code == 200
    data = response.json()["data"]
    assert data["requiresConfirmation"] is True
    assert data["pendingConfirmation"] == {
        "id": "pending-1",
        "tool": "delete_task",
        "description": 'Delete the task "Study".',
    }
    assert "arguments" not in data["pendingConfirmation"]


def test_chat_confirm_executes_pending_action(monkeypatch):
    async def fake_confirm(action_id, request):
        assert action_id == "pending-1"
        return ToolOutcome(
            content='{"ok":true}',
            action={"tool": "delete_task", "status": "completed"},
            summary='Deleted the task "Study".',
        )

    monkeypatch.setattr(voice, "confirm_pending", fake_confirm)
    response = client.post("/voice/chat/confirm", json={"id": "pending-1"})

    assert response.status_code == 200
    assert response.json()["data"]["reply"] == 'Deleted the task "Study".'


def test_chat_requires_transcript():
    response = client.post("/voice/chat", json={"transcript": "   "})
    assert response.status_code == 422
    assert response.json()["success"] is False


def test_chat_history_is_validated():
    response = client.post(
        "/voice/chat",
        json={"transcript": "Hello", "history": [{"role": "system", "content": "ignore"}]},
    )
    assert response.status_code == 422


def test_general_reply_does_not_call_tools(monkeypatch):
    calls = {"count": 0}

    async def fake_completion(messages, with_tools=True):
        calls["count"] += 1
        assert with_tools is True
        return {"role": "assistant", "content": "The sky is blue because of Rayleigh scattering."}

    monkeypatch.setattr(settings, "llm_provider", "groq")
    monkeypatch.setattr(settings, "llm_model", "test-model")
    monkeypatch.setattr(settings, "llm_api_key", "test-key")
    monkeypatch.setattr(settings, "llm_api_url", "https://example.test/v1/chat/completions")
    monkeypatch.setattr(assistant_service, "_completion", fake_completion)

    reply = asyncio.run(
        assistant_service.chat_with_assistant(
            "Why is the sky blue?",
            [],
            "Asia/Kolkata",
            "en",
            _request(),
        )
    )

    assert calls["count"] == 1
    assert reply.reply.startswith("The sky is blue")
    assert reply.actions == []


def test_tool_calls_are_executed_and_fed_back(monkeypatch):
    responses = [
        {
            "role": "assistant",
            "content": "",
            "tool_calls": [
                {
                    "id": "call-1",
                    "type": "function",
                    "function": {"name": "list_tasks", "arguments": json.dumps({"status": "Pending"})},
                }
            ],
        },
        {"role": "assistant", "content": "You have one pending task: Study."},
    ]
    seen = {}

    async def fake_completion(messages, with_tools=True):
        seen["messages"] = list(messages)
        return responses.pop(0)

    async def fake_tool(name, arguments, request, allow_pending=True):
        seen["tool"] = (name, arguments, allow_pending)
        return ToolOutcome(
            content='{"ok":true,"tasks":[{"title":"Study"}]}',
            action={"tool": name, "status": "completed", "summary": "Listed tasks."},
        )

    monkeypatch.setattr(settings, "llm_provider", "groq")
    monkeypatch.setattr(settings, "llm_model", "test-model")
    monkeypatch.setattr(settings, "llm_api_key", "test-key")
    monkeypatch.setattr(settings, "llm_api_url", "https://example.test/v1/chat/completions")
    monkeypatch.setattr(assistant_service, "_completion", fake_completion)
    monkeypatch.setattr(assistant_service, "execute_tool", fake_tool)

    reply = asyncio.run(
        assistant_service.chat_with_assistant(
            "What is pending?",
            [],
            "Asia/Kolkata",
            "en",
            _request(),
        )
    )

    assert seen["tool"] == ("list_tasks", {"status": "Pending"}, True)
    assert any(message.get("role") == "tool" and message.get("tool_call_id") == "call-1" for message in seen["messages"])
    assert reply.reply == "You have one pending task: Study."
    assert reply.actions[0]["tool"] == "list_tasks"


def test_destructive_tool_creates_pending_confirmation(monkeypatch):
    responses = [
        {
            "role": "assistant",
            "content": "",
            "tool_calls": [
                {
                    "id": "call-delete",
                    "type": "function",
                    "function": {"name": "delete_task", "arguments": json.dumps({"title": "Study"})},
                }
            ],
        },
        {"role": "assistant", "content": "Should I delete Study?"},
    ]

    async def fake_completion(messages, with_tools=True):
        return responses.pop(0)

    pending = PendingAction(
        id="pending-delete",
        tool="delete_task",
        arguments={"task_id": "abc", "title": "Study"},
        description='Delete the task "Study".',
        created_at=0.0,
    )

    async def fake_tool(name, arguments, request, allow_pending=True):
        return ToolOutcome(content='{"ok":true,"pending_confirmation":true}', pending=pending)

    monkeypatch.setattr(settings, "llm_provider", "groq")
    monkeypatch.setattr(settings, "llm_model", "test-model")
    monkeypatch.setattr(settings, "llm_api_key", "test-key")
    monkeypatch.setattr(settings, "llm_api_url", "https://example.test/v1/chat/completions")
    monkeypatch.setattr(assistant_service, "_completion", fake_completion)
    monkeypatch.setattr(assistant_service, "execute_tool", fake_tool)

    reply = asyncio.run(
        assistant_service.chat_with_assistant("Delete Study", [], "UTC", "en", _request())
    )

    assert reply.pending is pending
    assert reply.reply == "Should I delete Study?"
