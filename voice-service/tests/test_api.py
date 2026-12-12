from fastapi.testclient import TestClient

from app import main
from app.routes import voice
from app.services.speech import TranscriptionResult


client = TestClient(main.app)


def test_transcribe_returns_detected_language(monkeypatch):
    async def fake_transcribe(file, language=None):
        return TranscriptionResult(text="नमस्ते", language="hi", language_name="Hindi", language_probability=0.95)

    monkeypatch.setattr(voice, "transcribe_audio", fake_transcribe)
    response = client.post("/voice/transcribe", files={"file": ("clip.webm", b"audio-bytes", "audio/webm")})
    assert response.status_code == 200
    body = response.json()
    assert body["transcript"] == "नमस्ते"
    assert body["language"] == "hi"
    assert body["languageName"] == "Hindi"
    assert body["languageProbability"] == 0.95


def test_transcribe_passes_language_override(monkeypatch):
    captured: dict[str, object] = {}

    async def fake_transcribe(file, language=None):
        captured["language"] = language
        return TranscriptionResult(text="hello", language="te", language_name="Telugu")

    monkeypatch.setattr(voice, "transcribe_audio", fake_transcribe)
    response = client.post(
        "/voice/transcribe",
        files={"file": ("clip.webm", b"audio-bytes", "audio/webm")},
        data={"language": "te"},
    )
    assert response.status_code == 200
    assert captured["language"] == "te"


def test_command_forwards_and_merges_language_metadata(monkeypatch):
    captured: dict[str, object] = {}

    async def fake_forward(request, payload):
        captured["payload"] = payload
        return {
            "success": True,
            "data": {"command": payload["command"], "needsClarification": False, "requiresConfirmation": False, "result": {"message": "ok"}},
            "message": "ok",
        }

    monkeypatch.setattr(voice, "forward_command", fake_forward)
    response = client.post(
        "/voice/command",
        json={"command": {"action": "list_tasks", "target": "tasks", "needsClarification": False}, "confirmed": True, "language": "hi"},
    )
    assert response.status_code == 200
    assert captured["payload"]["language"] == "hi"
    data = response.json()["data"]
    assert data["language"] == "hi"
    assert data["languageName"] == "Hindi"


def test_speak_returns_audio(monkeypatch):
    from app.routes import voice as voice_route
    from app.services.tts import SpeechResult

    async def fake_speak(text, language=None):
        assert text == "Hello there"
        assert language == "en"
        return SpeechResult(audio=b"mp3-bytes", model="eleven_flash_v2_5")

    monkeypatch.setattr(voice_route, "synthesize_speech", fake_speak)
    response = client.post("/voice/speak", json={"text": "Hello there", "language": "en-US"})
    assert response.status_code == 200
    assert response.content == b"mp3-bytes"
    assert response.headers["content-type"] == "audio/mpeg"
    assert response.headers["x-tts-provider"] == "elevenlabs"


def test_transcribe_without_file_returns_consistent_error_envelope():
    response = client.post("/voice/transcribe")
    assert response.status_code == 422
    body = response.json()
    assert body["success"] is False
    assert body["error"]["message"]
    assert body["data"] is None


def test_command_interprets_create_transcript_and_forwards(monkeypatch):
    captured: dict[str, object] = {}

    async def fake_forward(request, payload):
        captured["payload"] = payload
        return {
            "success": True,
            "data": {
                "command": payload["command"],
                "needsClarification": False,
                "requiresConfirmation": False,
                "result": {"message": "ok", "data": {"task": {"title": "Study", "dueDateTime": payload["command"]["dueDateTime"]}}},
            },
            "message": "ok",
        }

    monkeypatch.setattr(voice, "forward_command", fake_forward)
    response = client.post(
        "/voice/command",
        json={"transcript": "Create a task named Study for 9 PM today", "timezone": "Asia/Kolkata"},
    )
    assert response.status_code == 200
    preview = response.json()["data"]
    assert preview["requiresConfirmation"] is True
    assert captured == {}
    response = client.post(
        "/voice/command",
        json={"command": preview["command"], "confirmed": True, "commandId": "test-create-study"},
    )
    assert response.status_code == 200
    command = captured["payload"]["command"]
    assert command["action"] == "create_task"
    assert command["title"] == "Study"
    assert command["dueDateTime"]
    assert "Study" in response.json()["message"]


def test_command_unsupported_transcript_does_not_forward(monkeypatch):
    forwarded = {"called": False}

    async def fake_forward(request, payload):
        forwarded["called"] = True
        return {}

    monkeypatch.setattr(voice, "forward_command", fake_forward)
    response = client.post("/voice/command", json={"transcript": "play some music", "timezone": "Asia/Kolkata"})
    assert response.status_code == 200
    body = response.json()
    assert body["data"]["needsClarification"] is True
    assert body["data"]["command"] is None
    assert forwarded["called"] is False


def test_conversational_response_does_not_forward_to_express(monkeypatch):
    from app.routes import voice
    from app.services.intent import IntentPlan

    forwarded = {"called": False}

    async def fake_interpret(*_args, **_kwargs):
        return IntentPlan(assistant_response="Hello. What would you like to work on?")

    async def fake_forward(*_args, **_kwargs):
        forwarded["called"] = True
        return {}

    monkeypatch.setattr(voice, "interpret", fake_interpret)
    monkeypatch.setattr(voice, "forward_command", fake_forward)
    response = client.post("/voice/command", json={"transcript": "Hello there", "timezone": "UTC", "language": "en"})
    assert response.status_code == 200
    assert response.json()["data"]["assistantResponse"].startswith("Hello")
    assert forwarded["called"] is False


def test_command_backend_error_is_localized(monkeypatch):
    from fastapi import HTTPException

    async def fake_forward(request, payload):
        raise HTTPException(status_code=502, detail="Backend could not be reached.")

    monkeypatch.setattr(voice, "forward_command", fake_forward)
    response = client.post(
        "/voice/command",
        json={"transcript": "Create a task named Study", "language": "hi", "timezone": "Asia/Kolkata", "confirmed": True},
    )
    assert response.status_code == 502
    body = response.json()
    assert body["success"] is False
    assert body["message"]
    assert body["language"] == "hi"


def test_command_rejects_forged_command(monkeypatch):
    async def fake_forward(request, payload):  # pragma: no cover - must not run
        raise AssertionError("should not forward an invalid command")

    monkeypatch.setattr(voice, "forward_command", fake_forward)
    response = client.post("/voice/command", json={"command": {"action": "drop_database", "target": "task"}})
    assert response.status_code == 200
    assert response.json()["success"] is False