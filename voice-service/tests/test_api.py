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


def test_transcribe_without_file_returns_consistent_error_envelope():
    response = client.post("/voice/transcribe")
    assert response.status_code == 422
    body = response.json()
    assert body["success"] is False
    assert body["error"]["message"]
    assert body["data"] is None